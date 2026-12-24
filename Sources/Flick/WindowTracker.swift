import AppKit
import ApplicationServices

struct WindowInfo: Sendable, Equatable {
    let wid: CGWindowID
    let pid: pid_t
    var title: String
    var appName: String
    var bundleID: String?
    /// Global frame, top-left origin (CG coordinates).
    var frame: CGRect
    var isMinimized = false
    var isFullscreen = false
    var appHidden = false
    var onOtherSpace = false
    /// kCGWindowSharingState is 0: the app forbids capture, so show its icon instead.
    var sharingDisabled = false

    /// On screen on this desktop: not minimized, not hidden with its app, not on another desktop.
    var isInFront: Bool { !isMinimized && !appHidden && !onOtherSpace }
}

enum TrackerEvent: Sendable {
    case upsert(WindowInfo, isNew: Bool, focusedInApp: Bool)
    case remove(CGWindowID)
    case focus(CGWindowID, pid: pid_t)
    case seed(stacking: [CGWindowID])
}

/// What the window server knows about a window, readable without asking its app.
struct CGInfo: Sendable {
    var wid: CGWindowID
    var pid: pid_t
    var layer: Int
    var bounds: CGRect
    var onScreen: Bool
    var sharingState: Int
    var title: String?
    var owner: String

    init?(_ d: [String: Any]) {
        guard let wid = d[kCGWindowNumber as String] as? CGWindowID,
              let pid = d[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        self.wid = wid
        self.pid = pid
        layer = d[kCGWindowLayer as String] as? Int ?? 0
        var r = CGRect.zero
        if let b = d[kCGWindowBounds as String] as? NSDictionary { r = CGRect(dictionaryRepresentation: b) ?? .zero }
        bounds = r
        onScreen = (d[kCGWindowIsOnscreen as String] as? Bool) ?? false
        sharingState = d[kCGWindowSharingState as String] as? Int ?? 1
        title = d[kCGWindowName as String] as? String
        owner = d[kCGWindowOwnerName as String] as? String ?? ""
    }

    static func list(_ option: CGWindowListOption, relativeTo wid: CGWindowID = kCGNullWindowID) -> [CGInfo] {
        let raw = CGWindowListCopyWindowInfo(option, wid) as? [[String: Any]] ?? []
        return raw.compactMap(CGInfo.init)
    }

    static func describe(_ wids: [CGWindowID]) -> [CGWindowID: CGInfo] {
        guard !wids.isEmpty else { return [:] }
        let ptrs = wids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let arr = ptrs.withUnsafeBufferPointer { buf -> CFArray in
            CFArrayCreate(nil, UnsafeMutablePointer(mutating: buf.baseAddress), buf.count, nil)
        }
        let raw = CGWindowListCreateDescriptionFromArray(arr) as? [[String: Any]] ?? []
        return Dictionary(raw.compactMap(CGInfo.init).map { ($0.wid, $0) }, uniquingKeysWith: { a, _ in a })
    }

    var isCandidate: Bool { layer == 0 && bounds.width >= 50 && bounds.height >= 50 }

    /// What a skipped window looked like: when this changes, it may have become a real window.
    struct Look: Equatable { var onScreen: Bool; var bounds: CGRect }
    var look: Look { Look(onScreen: onScreen, bounds: bounds) }
}

private final class AXRunLoopThread: Thread, @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private(set) var runLoop: CFRunLoop!

    override func main() {
        runLoop = CFRunLoopGetCurrent()
        // A dummy source keeps the run loop alive until observers are added.
        let ctx = UnsafeMutablePointer<CFRunLoopSourceContext>.allocate(capacity: 1)
        ctx.initialize(to: CFRunLoopSourceContext())
        let src = CFRunLoopSourceCreate(nil, 0, ctx)
        CFRunLoopAddSource(runLoop, src, .defaultMode)
        ready.signal()
        CFRunLoopRun()
    }

    func startAndWait() { qualityOfService = .userInitiated; name = "ax-observers"; start(); ready.wait() }
}

/// One watched app. Every query to the app runs on its own queue, so a hung app only stalls itself.
final class AppWatcher: @unchecked Sendable {
    let pid: pid_t
    let app: AXUIElement
    let queue: DispatchQueue
    let appName: String
    let bundleID: String?
    var observer: AXObserver?
    var hidden = false
    weak var tracker: WindowTracker?

    init(pid: pid_t, name: String, bundleID: String?) {
        self.pid = pid
        self.appName = name
        self.bundleID = bundleID
        app = AXUIElementCreateApplication(pid)
        queue = DispatchQueue(label: "app.\(pid)", qos: .userInitiated)
        // A hung app must not stall its queue for long (AltTab learned the same).
        AXUIElementSetMessagingTimeout(app, 0.5)
    }
}

private let axCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let watcher = Unmanaged<AppWatcher>.fromOpaque(refcon).takeUnretainedValue()
    let ref = AXRef(el: element)
    let name = notification as String
    watcher.queue.async { watcher.tracker?.handle(name, ref, watcher) }
}

/// Keeps the window list current from Accessibility notifications, entirely off the main thread.
final class WindowTracker: @unchecked Sendable {
    private let model = DispatchQueue(label: "tracker.model", qos: .userInitiated)
    private let axThread = AXRunLoopThread()
    private let emitter: @Sendable (TrackerEvent) -> Void
    // model-queue state
    private var watchers: [pid_t: AppWatcher] = [:]
    private var elements: [CGWindowID: AXRef] = [:]
    private var infos: [CGWindowID: WindowInfo] = [:]
    /// Windows found not to be real. They're rechecked for a while after their look changes (an app can describe
    /// a window late), then left alone until it changes again.
    private var rejected: [CGWindowID: Rejection] = [:]
    struct Rejection {
        var look: CGInfo.Look
        var since: Date
        static func settled(_ r: Rejection?, _ look: CGInfo.Look) -> Bool {
            guard let r, r.look == look else { return false }
            return Date().timeIntervalSince(r.since) > 10
        }
    }
    private var lastScan: [pid_t: Date] = [:]
    private var excluded: Set<String> = []
    private var sweepTimer: DispatchSourceTimer?
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private static let appNotifications = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
                                           kAXMainWindowChangedNotification, kAXApplicationHiddenNotification,
                                           kAXApplicationShownNotification]
    private static let windowNotifications = [kAXUIElementDestroyedNotification, kAXTitleChangedNotification,
                                              kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                                              kAXWindowMovedNotification, kAXWindowResizedNotification]

    init(emit: @escaping @Sendable (TrackerEvent) -> Void) {
        emitter = emit
    }

    private func emit(_ e: TrackerEvent) { emitter(e) }

    /// Forgets a window and tells the switcher. Model queue only.
    private func drop(_ wid: CGWindowID) {
        infos[wid] = nil; elements[wid] = nil
        emit(.remove(wid))
    }

    // MARK: Lifecycle

    struct AppDescriptor: Sendable { let pid: pid_t; let name: String; let bundleID: String?; let hidden: Bool }

    func start(apps: [AppDescriptor], excluded: Set<String>) {
        axThread.startAndWait()
        model.async {
            self.excluded = excluded
            let group = DispatchGroup()
            for a in apps { self.watch(a, group: group) }
            group.notify(queue: self.model) {
                // At launch, the on-screen stacking order is the best guess at recency.
                let stacking = CGInfo.list([.optionOnScreenOnly, .excludeDesktopElements])
                    .filter { $0.isCandidate }.map(\.wid).filter { self.infos[$0] != nil }
                self.emit(.seed(stacking: stacking))
            }
            self.startSweep()
        }
    }

    func setExcluded(_ ids: Set<String>) {
        model.async {
            self.excluded = ids
            for (pid, w) in self.watchers where w.bundleID.map(ids.contains) == true { self.unwatchOnModel(pid) }
        }
    }

    func appLaunched(_ a: AppDescriptor) { model.async { self.watch(a, group: nil) } }
    func appTerminated(_ pid: pid_t) { model.async { self.unwatchOnModel(pid) } }

    /// The frontmost app changed: its focused window moves to the front of the list.
    func appActivated(_ pid: pid_t) {
        model.async {
            guard let w = self.watchers[pid] else { return }
            w.queue.async {
                guard let win = w.app.element(kAXFocusedWindowAttribute), let wid = win.windowID else { return }
                let ref = AXRef(el: win)
                self.model.async {
                    if self.infos[wid] != nil { self.emit(.focus(wid, pid: pid)) }
                    else { w.queue.async { self.readAndUpsert(ref, w, isNew: true, focus: true) } }
                }
            }
        }
    }

    func appHiddenChanged(_ pid: pid_t, hidden: Bool) {
        model.async {
            self.watchers[pid]?.hidden = hidden
            for (wid, var info) in self.infos where info.pid == pid && info.appHidden != hidden {
                info.appHidden = hidden
                self.infos[wid] = info
                self.emit(.upsert(info, isNew: false, focusedInApp: false))
            }
        }
    }

    /// The user moved to another desktop: Accessibility now reports that desktop's windows.
    func spaceChanged() { model.async { for pid in self.watchers.keys { self.scheduleScan(pid, bruteForce: false) } } }

    /// Cheap window-server check, run when the switcher opens and every 2 s.
    func revalidate() { model.async { self.sweep() } }

    // MARK: Actions

    func raise(_ wid: CGWindowID) {
        withElement(wid) { el, _, info in
            if info.isMinimized {
                AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        }
    }

    func close(_ wid: CGWindowID) {
        withElement(wid) { el, _, _ in
            if let button = el.element(kAXCloseButtonAttribute) {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            }
        }
    }

    private func withElement(_ wid: CGWindowID, _ body: @escaping @Sendable (AXUIElement, AppWatcher, WindowInfo) -> Void) {
        model.async {
            guard let ref = self.elements[wid], let info = self.infos[wid], let w = self.watchers[info.pid] else { return }
            w.queue.async { body(ref.el, w, info) }
        }
    }

    // MARK: Watching apps (model queue)

    private func watch(_ a: AppDescriptor, group: DispatchGroup?) {
        guard a.pid != ownPID, watchers[a.pid] == nil, !(a.bundleID.map(excluded.contains) ?? false) else { return }
        let w = AppWatcher(pid: a.pid, name: a.name, bundleID: a.bundleID)
        w.hidden = a.hidden
        w.tracker = self
        watchers[a.pid] = w
        group?.enter()
        w.queue.async {
            self.subscribe(w, attempt: 0)
            self.scan(w, bruteForce: true)
            group?.leave()
        }
        // An app restoring its windows (after a restart, say) can't describe them all yet: look again a few times.
        for delay in [2.0, 8, 30] {
            w.queue.asyncAfter(deadline: .now() + delay) {
                if self.model.sync(execute: { self.watchers[w.pid] === w }) { self.scan(w, bruteForce: true) }
            }
        }
    }

    private func unwatchOnModel(_ pid: pid_t) {
        guard let w = watchers.removeValue(forKey: pid) else { return }
        w.queue.async {
            if let obs = w.observer {
                CFRunLoopRemoveSource(self.axThread.runLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
                Unmanaged.passUnretained(w).release()
                w.observer = nil
            }
        }
        for (wid, info) in infos where info.pid == pid {
            drop(wid)
        }
    }

    /// Apps that are still launching refuse observers: retry for a while, as AltTab does.
    private func subscribe(_ w: AppWatcher, attempt: Int) {
        if w.observer == nil {
            var obs: AXObserver?
            guard AXObserverCreate(w.pid, axCallback, &obs) == .success, let obs else { return }
            w.observer = obs
            _ = Unmanaged.passRetained(w)
            CFRunLoopAddSource(axThread.runLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        guard let obs = w.observer else { return }
        let refcon = Unmanaged.passUnretained(w).toOpaque()
        var failed = false
        for n in Self.appNotifications {
            let r = AXObserverAddNotification(obs, w.app, n as CFString, refcon)
            if r != .success && r != .notificationAlreadyRegistered { failed = true }
        }
        if failed && attempt < 20 {
            w.queue.asyncAfter(deadline: .now() + .milliseconds(250 * (attempt + 1))) {
                self.subscribe(w, attempt: attempt + 1)
            }
        }
    }

    private func subscribeWindow(_ el: AXUIElement, _ w: AppWatcher) {
        guard let obs = w.observer else { return }
        let refcon = Unmanaged.passUnretained(w).toOpaque()
        for n in Self.windowNotifications { AXObserverAddNotification(obs, el, n as CFString, refcon) }
    }

    // MARK: Notifications (app queue)

    func handle(_ name: String, _ ref: AXRef, _ w: AppWatcher) {
        switch name {
        case kAXWindowCreatedNotification:
            readAndUpsert(ref, w, isNew: true, focus: false)
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            guard let wid = ref.el.windowID else { return }
            model.async {
                if self.infos[wid] != nil { self.emit(.focus(wid, pid: w.pid)) }
                else { w.queue.async { self.readAndUpsert(ref, w, isNew: true, focus: true) } }
            }
        case kAXUIElementDestroyedNotification:
            model.async {
                guard let wid = self.elements.first(where: { $0.value == ref })?.key else { return }
                self.drop(wid)
            }
        case kAXApplicationHiddenNotification: appHiddenChanged(w.pid, hidden: true)
        case kAXApplicationShownNotification: appHiddenChanged(w.pid, hidden: false)
        default:
            readAndUpsert(ref, w, isNew: false, focus: false)
        }
    }

    private func readAndUpsert(_ ref: AXRef, _ w: AppWatcher, isNew: Bool, focus: Bool) {
        guard let wid = ref.el.windowID else { return }
        let cg = CGInfo.describe([wid])[wid]
        guard let info = makeInfo(ref.el, wid: wid, w, cg: cg) else {
            model.async { if self.infos[wid] != nil { self.drop(wid) } }
            return
        }
        let focusedInApp = focus || w.app.element(kAXFocusedWindowAttribute).map { CFEqual($0, ref.el) } == true
        let known = model.sync { self.infos[wid] != nil }
        if !known { subscribeWindow(ref.el, w) }
        model.async {
            let wasKnown = self.infos[wid] != nil
            self.infos[wid] = info
            self.elements[wid] = ref
            self.rejected[wid] = nil
            self.emit(.upsert(info, isNew: !wasKnown, focusedInApp: focusedInApp && (isNew || !wasKnown)))
            if focus { self.emit(.focus(wid, pid: w.pid)) }
        }
    }

    /// Decides whether an AX window is a real, switchable window.
    private func makeInfo(_ el: AXUIElement, wid: CGWindowID, _ w: AppWatcher, cg: CGInfo?) -> WindowInfo? {
        guard let a = el.windowAttributes() else { return nil }
        guard a.subrole == kAXStandardWindowSubrole || a.subrole == kAXDialogSubrole else { return nil }
        if let cg, cg.layer != 0 { return nil }  // Picture-in-picture, panels, overlays.
        let frame = (cg?.bounds).flatMap { $0.isEmpty ? nil : $0 } ?? a.frame ?? .zero
        guard frame.width >= 50, frame.height >= 50 else { return nil }  // Splash screens and stubs.
        let onScreen = cg?.onScreen ?? false
        if !a.minimized && !w.hidden && !onScreen && WindowServer.spaces(of: wid).isEmpty {
            return nil  // On no desktop: Electron keeps closed windows alive this way.
        }
        return WindowInfo(wid: wid, pid: w.pid, title: a.title ?? cg?.title ?? "", appName: w.appName,
                          bundleID: w.bundleID, frame: frame, isMinimized: a.minimized,
                          isFullscreen: a.fullscreen, appHidden: w.hidden,
                          onOtherSpace: !onScreen && !a.minimized && !w.hidden,
                          sharingDisabled: cg?.sharingState == 0)
    }

    // MARK: Scanning (app queue)

    private func scheduleScan(_ pid: pid_t, bruteForce: Bool) {
        guard let w = watchers[pid] else { return }
        let now = Date()
        if let last = lastScan[pid], now.timeIntervalSince(last) < 1, !bruteForce { return }
        lastScan[pid] = now
        w.queue.async { self.scan(w, bruteForce: bruteForce) }
    }

    private func scan(_ w: AppWatcher, bruteForce: Bool) {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(w.app, kAXWindowsAttribute as CFString, &value)
        // A hung or busy app keeps what we already know about it.
        guard err == .success || err == .noValue else { return }
        if let hidden = w.app.bool("AXHidden") { w.hidden = hidden }
        var found: [CGWindowID: AXUIElement] = [:]
        for el in (value as? [AXUIElement]) ?? [] { if let id = el.windowID { found[id] = el } }

        let cgWindows = CGInfo.list([.optionAll, .excludeDesktopElements]).filter { $0.pid == w.pid && $0.isCandidate }
        let cgByID = Dictionary(cgWindows.map { ($0.wid, $0) }, uniquingKeysWith: { a, _ in a })
        let alreadyRejected = model.sync { rejected }
        if bruteForce || cgWindows.contains(where: {
            found[$0.wid] == nil && !Rejection.settled(alreadyRejected[$0.wid], $0.look) && !WindowServer.spaces(of: $0.wid).isEmpty
        }) {
            for el in Self.windowsByRemoteToken(pid: w.pid) {
                if let id = el.windowID, found[id] == nil { found[id] = el }
            }
        }

        var results: [(AXRef, WindowInfo)] = []
        var rejectedNow: [CGWindowID: CGInfo.Look] = [:]
        for (wid, el) in found {
            if let info = makeInfo(el, wid: wid, w, cg: cgByID[wid]) { results.append((AXRef(el: el), info)) }
            else { rejectedNow[wid] = cgByID[wid]?.look ?? CGInfo.Look(onScreen: false, bounds: .null) }
        }
        for (wid, cg) in cgByID where found[wid] == nil { rejectedNow[wid] = cg.look }
        let known = model.sync { Set(infos.keys) }
        for (ref, info) in results where !known.contains(info.wid) { subscribeWindow(ref.el, w) }

        let results_ = results, rejected_ = rejectedNow
        model.async {
            let results = results_, rejectedNow = rejected_
            let alive = Set(results.map { $0.1.wid })
            for (wid, info) in self.infos where info.pid == w.pid && !alive.contains(wid) {
                self.drop(wid)
            }
            for (ref, info) in results {
                let isNew = self.infos[info.wid] == nil
                let changed = self.infos[info.wid] != info
                self.infos[info.wid] = info
                self.elements[info.wid] = ref
                if changed { self.emit(.upsert(info, isNew: isNew, focusedInApp: false)) }
            }
            let now = Date()
            for (wid, look) in rejectedNow where self.rejected[wid]?.look != look {
                self.rejected[wid] = Rejection(look: look, since: now)
            }
        }
    }

    /// Windows on other desktops are missing from kAXWindowsAttribute. Their elements can still be made from a
    /// remote token (pid, 0, "coco", element id) — the technique AltTab uses.
    static func windowsByRemoteToken(pid: pid_t) -> [AXUIElement] {
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: pid, toByteOffset: 0, as: pid_t.self)
            raw.storeBytes(of: Int32(0), toByteOffset: 4, as: Int32.self)
            raw.storeBytes(of: Int32(0x636f636f), toByteOffset: 8, as: Int32.self)
        }
        var result: [AXUIElement] = []
        let deadline = Date().addingTimeInterval(0.3)
        for id: UInt64 in 0..<1000 {
            token.withUnsafeMutableBytes { $0.storeBytes(of: id, toByteOffset: 12, as: UInt64.self) }
            guard let el = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(el, 0.1)
            if let subrole = el.string(kAXSubroleAttribute),
               subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole {
                result.append(el)
            }
            if id % 64 == 0 && Date() > deadline { break }
        }
        return result
    }

    // MARK: Sweep (model queue)

    private func startSweep() {
        let t = DispatchSource.makeTimerSource(queue: model)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.sweep() }
        t.resume()
        sweepTimer = t
    }

    /// Finds windows that vanished without a notification, and new ones no notification told us about.
    private func sweep() {
        let all = CGInfo.list([.optionAll, .excludeDesktopElements])
        let byID = Dictionary(all.map { ($0.wid, $0) }, uniquingKeysWith: { a, _ in a })
        for (wid, info) in infos {
            guard let cg = byID[wid] else { drop(wid); continue }
            if !info.isMinimized && !info.appHidden && !cg.onScreen && WindowServer.spaces(of: wid).isEmpty {
                drop(wid); continue
            }
            let onOther = !cg.onScreen && !info.isMinimized && !info.appHidden
            let sharing = cg.sharingState == 0
            if onOther != info.onOtherSpace || sharing != info.sharingDisabled || (cg.onScreen && cg.bounds != info.frame) {
                var n = info
                n.onOtherSpace = onOther
                n.sharingDisabled = sharing
                if cg.onScreen && !cg.bounds.isEmpty { n.frame = cg.bounds }
                infos[wid] = n
                emit(.upsert(n, isNew: false, focusedInApp: false))
            }
        }
        var pidsToScan = Set<pid_t>()
        for cg in all where cg.isCandidate && infos[cg.wid] == nil && !Rejection.settled(rejected[cg.wid], cg.look) && watchers[cg.pid] != nil {
            pidsToScan.insert(cg.pid)
        }
        for pid in pidsToScan { scheduleScan(pid, bruteForce: false) }
    }
}
