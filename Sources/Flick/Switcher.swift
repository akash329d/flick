import AppKit
import Carbon.HIToolbox
import SwitcherCore

/// Ties keys, mouse, window list, panel, previews and focusing together. Main thread only.
@MainActor
final class Switcher {
    let taps = EventTaps()
    let panel = SwitcherPanel()
    let overlay = PictureOverlay()
    let previews = Previews()
    private(set) var tracker: WindowTracker!
    private let focusQueue = DispatchQueue(label: "focus", qos: .userInteractive)

    // Window list
    private var running = false  // The key tap is on.
    private var hoverButton: TileButton?
    private var windows: [CGWindowID: WindowInfo] = [:]
    private var order = WindowOrder<CGWindowID>()
    private var frontPID: pid_t = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    private var icons: [pid_t: NSImage] = [:]

    // Session
    private var keys = KeyMachine()
    private var session = 0
    private var items: [CGWindowID] = []        // All windows in this session, in order.
    private var shown: [CGWindowID] = []        // After search filtering.
    private var selection = 0
    private var hover: Int?
    private var query: String?
    private var openedAt = Date.distantPast
    private var screenshotMode = false
    private var swallowedMouseDown: Set<Int64> = []
    private var selfCausedActivationUntil = Date.distantPast
    private var screen: NSScreen = NSScreen.main ?? NSScreen.screens[0]

    // Waiting for a window to arrive
    private var arrivalTimer: Timer?
    private var arrivalTarget: CGWindowID?
    private var switchID = 0
    private var revealTimer: DispatchSourceTimer?
    private var shiftRepeat: Timer?


    init() {
        tracker = WindowTracker { event in
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.apply(event) } }
        }
        previews.window = { [weak self] in self?.windows[$0] }
        previews.onImage = { [weak self] wid in self?.imageArrived(wid) }
        taps.onKey = { [weak self] type, event in self?.key(type, event) ?? false }
        taps.onMouse = { [weak self] type, event in self?.mouse(type, event) ?? false }
        applySettings()
    }

    // MARK: Startup

    func start() -> Bool {
        guard taps.start() else { return false }
        running = true
        applySettings()
        let ws = NSWorkspace.shared
        let apps = ws.runningApplications.filter { $0.activationPolicy != .prohibited }.map(Self.descriptor)
        tracker.start(apps: apps, excluded: Set(Settings.excludedBundleIDs))
        let nc = ws.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let d = Self.descriptor(app)
            MainActor.assumeIsolated { self?.tracker.appLaunched(d) }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.tracker.appTerminated(pid); self?.icons[pid] = nil }
        }
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.appActivated(pid) }
        }
        for (name, hidden) in [(NSWorkspace.didHideApplicationNotification, true), (NSWorkspace.didUnhideApplicationNotification, false)] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                MainActor.assumeIsolated { self?.tracker.appHiddenChanged(pid, hidden: hidden) }
            }
        }
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tracker.spaceChanged() }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.taps.check() }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.taps.check()
                self.previews.dropAll(recapture: self.order.ids)
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .init(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KeyMap.resetLayout() }
        }
        NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePreviewSize() }
        }
        return true
    }

    nonisolated static func descriptor(_ app: NSRunningApplication) -> WindowTracker.AppDescriptor {
        .init(pid: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "App",
              bundleID: app.bundleIdentifier, hidden: app.isHidden)
    }

    func enablePreviews(_ on: Bool) {
        guard on != previews.enabled else { return }
        previews.enabled = on
        if on { for (i, wid) in order.ids.enumerated() { previews.schedule(wid, after: 0.1 + Double(i) * 0.02) } }
    }

    private func applySettings() {
        keys.config.trigger = Settings.trigger.mods
        keys.config.shiftTapGoesBack = Settings.shiftTapGoesBack
        SkyLight.setSystemCommandTab(!(running && Settings.trigger == .command))
        panel.applyTheme(Settings.theme)
        tracker?.setExcluded(Set(Settings.excludedBundleIDs))
        updatePreviewSize()
    }

    private func updatePreviewSize() {
        let s = NSScreen.main ?? NSScreen.screens[0]
        let l = Layout.layout(aspects: [1.6], screen: s.frame.size, preset: Settings.size)
        previews.tileHeight = l.previewHeight
    }

    // MARK: Window list events

    private func apply(_ event: TrackerEvent) {
        switch event {
        case .seed(let stacking):
            order.seed(stacking: stacking, others: order.ids)
        case .upsert(let info, let isNew, let focusedInApp):
            let old = windows[info.wid]
            windows[info.wid] = info
            if isNew || !order.contains(info.wid) {
                order.add(info.wid, focused: focusedInApp && info.pid == frontPID)
                previews.schedule(info.wid)
                if keys.active { sessionAdd(info.wid) }
            } else if let old, keys.active, let i = shown.firstIndex(of: info.wid) {
                if old.title != info.title || old.frame.size != info.frame.size {
                    relayout()
                } else if old != info {
                    panel.updateTile(i, info: info, icon: icon(info), image: previews.images[info.wid])
                    CATransaction.flush()
                }
            }
            if let old, old.frame != info.frame { previews.schedule(info.wid); previews.engine.invalidateContent() }
            if let old, old.isMinimized != info.isMinimized { previews.schedule(info.wid) }
        case .remove(let wid):
            windows[wid] = nil
            order.remove(wid)
            previews.forget(wid)
            if keys.active { sessionRemove(wid) }
        case .focus(let wid, let pid):
            // Ignore focus changes inside background apps.
            guard pid == frontPID, windows[wid] != nil else { return }
            let previous = order.ids.first
            order.focus(wid)
            if let previous, previous != wid { previews.schedule(previous) }
            previews.schedule(wid)
        }
    }

    private func appActivated(_ pid: pid_t) {
        frontPID = pid
        tracker.appActivated(pid)
        // A stay-open panel would swallow typing meant for the app that just came forward.
        if keys.active && keys.stayOpen && Date() > selfCausedActivationUntil && pid != getpid() {
            cancel(eventTime: 0)
        }
    }

    private func icon(_ info: WindowInfo) -> NSImage {
        if let i = icons[info.pid] { return i }
        let i = NSRunningApplication(processIdentifier: info.pid)?.icon ?? NSWorkspace.shared.icon(for: .application)
        icons[info.pid] = i
        return i
    }

    // MARK: Keys

    private func key(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let mods = KeyMap.mods(event.flags)
        let ke: KeyEvent
        switch type {
        case .keyDown:
            let k: Key = keys.active || code == 48 || code == KeyMap.aboveTab ? KeyMap.key(code) : .other
            ke = KeyEvent(.down, code: code, key: k, mods: mods,
                          isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .keyUp: ke = KeyEvent(.up, code: code, mods: mods)
        case .flagsChanged: ke = KeyEvent(.flags, code: code, mods: mods)
        default: return false
        }
        if type == .keyDown && !keys.active && code == 48 {
            keys.config.voiceOverOn = NSWorkspace.shared.isVoiceOverEnabled
        }
        if type != .keyUp { shiftRepeat?.invalidate() }
        let result = keys.handle(ke)
        let t = event.timestamp
        for action in result.actions { perform(action, eventTime: t) }
        if keys.active && type != .keyUp { previews.noteKey() }
        if type == .flagsChanged && result.actions == [.move(.previous)] { repeatShift() }
        return result.consume
    }

    /// macOS repeats a held Tab but not a held modifier, so repeat Shift here, at the same rate.
    private func repeatShift() {
        let timer = Timer(fire: Date() + NSEvent.keyRepeatDelay, interval: NSEvent.keyRepeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.keys.active else { self?.shiftRepeat?.invalidate(); return }
                self.move(.previous, eventTime: LatencyLog.now())
                self.previews.noteKey()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        shiftRepeat = timer
    }

    private func perform(_ action: KeyAction, eventTime: UInt64) {
        switch action {
        case .open(let reverse, _, let appOnly): open(reverse: reverse, appOnly: appOnly, eventTime: eventTime)
        case .move(let d): move(d, eventTime: eventTime)
        case .commit: commit(eventTime: eventTime, label: "release-switch")
        case .cancel: cancel(eventTime: eventTime)
        case .closeSelected: closeSelected()
        case .quitSelected: quitSelected()
        case .startSearch:
            query = ""
            relayout()
        case .query(let q):
            query = q
            applySearch()
        case .screenshotShortcut:
            screenshotMode = true
        }
    }

    // MARK: Session

    private func open(reverse: Bool, appOnly: Bool, eventTime: UInt64) {
        session += 1
        let thisSession = session
        tracker.revalidate()
        openedAt = Date()
        screenshotMode = false
        query = nil
        hover = nil
        items = order.ids.filter { windows[$0] != nil }
        if appOnly, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            items = items.filter { windows[$0]?.pid == pid }
        }
        guard !items.isEmpty else { keys.end(); return }  // Nothing to switch to.
        shown = items
        let first = items.first.flatMap { windows[$0] }
        let notInFront = first.map { !$0.isInFront } ?? false
        selection = StartSelection.index(.init(count: shown.count, firstIsNotInFront: notInFront, reverse: reverse))
        screen = screenWithMouse()
        panel.resetScroll()
        previews.clearFullSize()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutPanel()
        panel.orderIn()
        CATransaction.commit()
        CATransaction.flush()
        taps.setMouseEnabled(true)
        if let wid = selectedWID { previews.refreshFullSize(wid) }
        previews.startLive { [weak self] in self?.shown ?? [] }

        // Reveal exactly `delay` after the key event itself (not after we finished handling it), with no timer
        // leeway: the time spent getting here is absorbed into the delay instead of added to it.
        let delayNs = UInt64(Settings.revealDelay) * 1_000_000
        let fireAt = eventTime > 0 ? eventTime + delayNs : LatencyLog.now() + delayNs
        revealTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: DispatchTime(uptimeNanoseconds: fireAt), leeway: .nanoseconds(0))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.session == thisSession, self.keys.active else { return }
                self.panel.reveal()
                CATransaction.flush()
                self.keys.visible = true
                LatencyLog.record("first-tab-panel", since: eventTime, expectedMs: Double(delayNs) / 1e6)
            }
        }
        timer.resume()
        revealTimer = timer
    }

    private var selectedWID: CGWindowID? { shown.indices.contains(selection) ? shown[selection] : nil }

    private func layoutPanel() {
        let aspects = shown.compactMap { windows[$0] }.map { $0.frame.height > 0 ? $0.frame.width / $0.frame.height : 1.6 }
        let layout = Layout.layout(aspects: aspects, screen: screen.frame.size, preset: Settings.size)
        previews.tileHeight = layout.previewHeight
        let style = TileStyle(preset: Settings.size, metrics: LayoutMetrics(), scale: screen.backingScaleFactor,
                              dark: panel.isDark, accent: .controlAccentColor)
        panel.show(layout: layout, items: shown.compactMap { windows[$0] }, icon: { [unowned self] in self.icon($0) },
                   image: { [unowned self] in self.previews.images[$0] }, selection: selection, hover: hover,
                   screen: screen, style: style, query: query)
    }

    private func relayout() {
        guard keys.active else { return }
        selection = min(selection, max(0, shown.count - 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutPanel()
        CATransaction.commit()
        CATransaction.flush()
    }

    private func move(_ d: Direction, eventTime: UInt64) {
        guard !shown.isEmpty else { return }
        selection = Navigation.move(from: selection, d, layout: panel.layout)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setStates(selection: selection, hover: hover)
        panel.scroll(toShow: selection)
        CATransaction.commit()
        CATransaction.flush()
        LatencyLog.record("tab-highlight", since: eventTime)
        if let wid = selectedWID { previews.refreshFullSize(wid) }
    }

    private func applySearch() {
        let selected = selectedWID
        let infos = items.compactMap { windows[$0] }
        let idx = Search.filter(infos.map { ($0.title, $0.appName) }, query: query ?? "")
        shown = idx.map { infos[$0].wid }
        selection = selected.flatMap { shown.firstIndex(of: $0) } ?? 0
        relayout()
        if let wid = selectedWID { previews.refreshFullSize(wid) }
    }

    private func sessionAdd(_ wid: CGWindowID) {
        guard !items.contains(wid) else { return }
        items.append(wid)  // A window opened while the panel is up goes last.
        if query == nil { shown.append(wid) } else { applySearch(); return }
        relayout()
    }

    private func sessionRemove(_ wid: CGWindowID) {
        guard items.contains(wid) else { return }
        let old = shown
        items.removeAll { $0 == wid }
        shown.removeAll { $0 == wid }
        selection = SelectionAfterChange.index(old: old, selected: selection, new: shown)
        if shown.isEmpty { cancel(eventTime: 0); return }
        relayout()
        if let s = selectedWID { previews.refreshFullSize(s) }
    }

    private func imageArrived(_ wid: CGWindowID) {
        guard keys.active, let i = shown.firstIndex(of: wid), let info = windows[wid] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.updateTile(i, info: info, icon: icon(info), image: previews.images[wid])
        CATransaction.commit()
    }

    private func endSession() {
        keys.end()
        previews.stopLive()
        hover = nil
        query = nil
    }

    private func cancel(eventTime: UInt64) {
        endSession()
        hidePanel()
        if !overlay.isShowing { taps.setMouseEnabled(false) }
        CATransaction.flush()
        LatencyLog.record("esc-hide", since: eventTime)
    }

    private func hidePanel() {
        panel.hide()
        previews.clearFullSize()
    }

    private func closeSelected() {
        guard let wid = selectedWID, windows[wid] != nil else { return }
        selfCausedActivationUntil = Date().addingTimeInterval(1)
        tracker.close(wid)
    }

    private func quitSelected() {
        guard let wid = selectedWID, let info = windows[wid] else { return }
        selfCausedActivationUntil = Date().addingTimeInterval(2)
        NSRunningApplication(processIdentifier: info.pid)?.terminate()
    }

    // MARK: Switching

    private func commit(eventTime: UInt64, label: String) {
        guard let wid = selectedWID, let info = windows[wid] else { cancel(eventTime: eventTime); return }
        endSession()
        switchTo(info, eventTime: eventTime, label: label)
    }

    /// The trick: apps are slow to raise windows, so show the full-size picture where the window is, in the
    /// same frame the panel hides, and remove it once the real window is on top.
    private func switchTo(_ info: WindowInfo, eventTime: UInt64, label: String) {
        let wid = info.wid
        let previousFront = order.ids.first
        order.focus(wid)  // Don't wait for a notification.
        frontPID = info.pid
        let panelWasVisible = panel.revealed
        switchID += 1
        ensureArrival(info, switchID: switchID)

        if let picture = pictureFor(info) {
            overlay.show(picture.image, cgFrame: picture.frame, wid: wid, scale: screen.backingScaleFactor)
            hidePanel()
            CATransaction.flush()
            LatencyLog.record(label, since: eventTime)
            focus(info)
            waitForArrival(wid, maxWait: 1.0) { [weak self] in
                guard let self else { return }
                if self.overlay.wid == wid {
                    self.overlay.hide()
                    if !self.keys.active { self.taps.setMouseEnabled(false) }
                    CATransaction.flush()
                }
            }
        } else if panelWasVisible {
            // No picture: keep the panel up until the window arrives, at most 60 ms.
            focus(info)
            waitForArrival(wid, maxWait: 0.06) { [weak self] in
                guard let self, !self.keys.active else { return }
                self.hidePanel()
                self.taps.setMouseEnabled(self.overlay.isShowing)
                CATransaction.flush()
                LatencyLog.record(label + "-nopic", since: eventTime)
            }
        } else {
            hidePanel()
            CATransaction.flush()
            focus(info)
            if !overlay.isShowing { taps.setMouseEnabled(false) }
            LatencyLog.record(label + "-nopanel", since: eventTime)
        }
        if let previousFront, previousFront != wid { previews.schedule(previousFront) }
    }

    /// Only on-screen windows that are their app's last-used window: otherwise typing could land in another
    /// window of the app while the picture hides it.
    private func pictureFor(_ info: WindowInfo) -> (image: CGImage, frame: CGRect)? {
        guard let fs = previews.fullSize, fs.wid == info.wid,
              info.isInFront, !info.sharingDisabled,
              order.ids.first(where: { windows[$0]?.pid == info.pid }) == info.wid
        else { return nil }
        guard let cg = CGInfo.describe([info.wid])[info.wid], cg.onScreen, cg.bounds == fs.frame,
              !CaptureEngine.isOffStage(info.wid)
        else { return nil }
        return (fs.image, fs.frame)
    }

    private func focus(_ info: WindowInfo) {
        if info.appHidden { NSRunningApplication(processIdentifier: info.pid)?.unhide() }
        reraise(info)
    }

    /// Checks a few times after a switch that the window really came to the top, raising it again if not.
    private func ensureArrival(_ info: WindowInfo, switchID: Int) {
        for delay in [0.12, 0.35, 0.7] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.switchID == switchID, !self.keys.active,
                          self.windows[info.wid] != nil, !info.isMinimized || delay > 0.3,
                          WindowServer.topNormalWindow() != info.wid else { return }
                    self.reraise(info)
                }
            }
        }
    }

    /// Activates the app, then raises the window. Raised while its app is still inactive, a window can land below
    /// the active app's windows and stay there (seen with Finder on macOS 27): activation alone no longer raises it.
    /// Called again after a switch if the window still isn't on top.
    private func reraise(_ info: WindowInfo) {
        let pid = info.pid, wid = info.wid, tracker = self.tracker!
        focusQueue.async {
            SkyLight.focus(pid: pid, wid: wid)
            tracker.raise(wid)
        }
    }

    /// Polls the window order (AXRaise returns early) until `wid` is the topmost normal window.
    private func waitForArrival(_ wid: CGWindowID, maxWait: TimeInterval, done: @escaping @MainActor () -> Void) {
        arrivalTimer?.invalidate()
        arrivalTarget = wid
        let deadline = Date().addingTimeInterval(maxWait)
        let check: @MainActor () -> Bool = {
            Date() >= deadline || WindowServer.topNormalWindow() == wid
        }
        if check() { done(); return }
        let t = Timer(timeInterval: 0.004, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.arrivalTarget == wid else { done(); return }  // Superseded by a newer switch.
                if check() { self.arrivalTimer?.invalidate(); self.arrivalTimer = nil; self.arrivalTarget = nil; done() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        arrivalTimer = t
    }

    // MARK: Mouse

    private func mouse(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let cg = event.location
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let p = CGPoint(x: cg.x, y: primaryHeight - cg.y)
        let eventNumber = event.getIntegerValueField(.mouseEventNumber)

        switch type {
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            return swallowedMouseDown.remove(eventNumber) != nil
        default: break
        }

        // The picture is up and the session is over: swallow clicks until the window arrives.
        guard keys.active else {
            if overlay.isShowing, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type) {
                swallowedMouseDown.insert(eventNumber)
                return true
            }
            return false
        }

        switch type {
        case .mouseMoved, .leftMouseDragged:
            let h = panel.revealed ? panel.hit(p) : nil
            let newHover = h?.index, onButton = h?.button
            if newHover != hover || onButton != hoverButton {
                hover = newHover
                hoverButton = onButton
                CATransaction.begin(); CATransaction.setDisableActions(true)
                panel.setStates(selection: selection, hover: hover, hotButton: onButton)
                CATransaction.commit()
                CATransaction.flush()
            }
            return false
        case .scrollWheel:
            guard panel.contains(p) else { return false }
            if panel.layout.scrolls {
                let dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
                CATransaction.begin(); CATransaction.setDisableActions(true)
                panel.scroll(by: -dy)
                CATransaction.commit()
                CATransaction.flush()
            }
            return true  // The wheel never moves the selection.
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if passClickToScreenshot(at: cg) { return false }
            swallowedMouseDown.insert(eventNumber)
            let clicks = event.getIntegerValueField(.mouseEventClickState)
            guard panel.revealed, panel.contains(p) else {
                // A click outside cancels on mouse down, and no window receives it.
                cancel(eventTime: event.timestamp)
                return true
            }
            guard let h = panel.hit(p) else { return true }
            let middle = type == .otherMouseDown && event.getIntegerValueField(.mouseEventButtonNumber) == 2
            let button = middle ? .close : type == .leftMouseDown ? h.button : nil
            if let button {
                // A double click must close only one window.
                if clicks <= 1 {
                    selection = h.index
                    if button == .close { closeSelected() } else { quitSelected() }
                }
                return true
            }
            if type == .leftMouseDown {
                selection = h.index
                endSession()
                if let wid = selectedWID, let info = windows[wid] {
                    switchTo(info, eventTime: event.timestamp, label: "click-switch")
                }
            }
            return true
        default:
            return false
        }
    }

    /// Keeps Cmd+Shift+4 working with the panel up: clicks on windows above the panel, or while a
    /// screencapture process started after the panel opened, go through.
    private func passClickToScreenshot(at cgPoint: CGPoint) -> Bool {
        guard screenshotMode else { return false }
        let ours = Set([panel.window.windowNumber, overlay.window.windowNumber].map { CGWindowID($0) })
        let above = CGInfo.list([.optionOnScreenAboveWindow], relativeTo: CGWindowID(panel.window.windowNumber))
        if above.contains(where: { !ours.contains($0.wid) && $0.bounds.contains(cgPoint) }) { return true }
        return ProcessList.screencaptureRunning(since: openedAt)
    }

    private func screenWithMouse() -> NSScreen {
        let m = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

extension WindowServer {
    /// The topmost normal (layer 0) on-screen window, read from the window server without asking any app.
    static func topNormalWindow() -> CGWindowID? {
        // CGWindowListCreate returns bare ids, much cheaper than full descriptions.
        guard let arr = _CGWindowListCreate(CGWindowListOption([.optionOnScreenOnly, .excludeDesktopElements]).rawValue,
                                            kCGNullWindowID)?.takeRetainedValue() else { return nil }
        let wids = (0..<CFArrayGetCount(arr)).map { CGWindowID(UInt(bitPattern: CFArrayGetValueAtIndex(arr, $0))) }
        var start = 0
        while start < wids.count {
            let chunk = Array(wids[start..<min(start + 8, wids.count)])
            let infos = CGInfo.describe(chunk)
            for wid in chunk {
                if let i = infos[wid], i.layer == 0, i.bounds.width > 1 { return wid }
            }
            start += 8
        }
        return nil
    }
}

enum ProcessList {
    /// Whether a `screencapture` process started at or after `since` is running.
    static func screencaptureRunning(since: Date) -> Bool {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            var info = proc_bsdinfo()
            let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            guard size == Int32(MemoryLayout<proc_bsdinfo>.size) else { continue }
            let name = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard name == "screencapture" else { continue }
            let started = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
            if started >= since.addingTimeInterval(-0.5) { return true }
        }
        return false
    }
}
