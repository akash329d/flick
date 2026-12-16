import AppKit

@MainActor
enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }  // Never AXIsProcessTrustedWithOptions(prompt): its alert can block the Screen Recording one.

    /// Set once a grant is seen, until relaunch, when preflight is accurate again. Not saved: a revoke must show.
    private static var screenRecordingSeen = false

    static var screenRecording: Bool {
        if screenRecordingSeen { return true }
        // CGPreflightScreenCaptureAccess can stay false until relaunch; reading another app's window title also proves it.
        if CGPreflightScreenCaptureAccess() || canReadOtherWindowTitles() {
            screenRecordingSeen = true
            return true
        }
        return false
    }

    private static func canReadOtherWindowTitles() -> Bool {
        let me = getpid()
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return raw.contains { d in
            guard (d[kCGWindowOwnerPID as String] as? pid_t) != me,
                  (d[kCGWindowLayer as String] as? Int) == 0,
                  let owner = d[kCGWindowOwnerName as String] as? String, !["Dock", "Window Server"].contains(owner),
                  let name = d[kCGWindowName as String] as? String else { return false }
            return !name.isEmpty
        }
    }

    static let accessibilityURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static let screenRecordingURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// What System Settings calls the Accessibility list on this macOS.
    static var accessibilityName: String {
        if usesProtectionOverride { return "System & App Protection Override" }
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 { return "Device Control and Data Access" }
        return "Accessibility"
    }

    /// macOS 27.3 moved the grant to a protection override added with the Add button.
    static var usesProtectionOverride: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 3, patchVersion: 0))
    }

    static var accessibilityHelp: String {
        if usesProtectionOverride {
            return "Click Add, choose Flick, then choose Override System Protections. Choose Apps doesn’t let Flick see key presses."
        }
        return "Turn on Flick in the list. If it’s not there, drag in the Flick icon shown below System Settings."
    }
}

/// A card for one permission: ticks when granted.
@MainActor
private final class PermissionCard: NSView {
    let check = NSImageView()
    let button: NSButton

    init(symbol: String, title: String, detail: String, buttonTitle: String, action: @escaping () -> Void) {
        button = NSButton(title: buttonTitle, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 24, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        icon.widthAnchor.constraint(equalToConstant: 34).isActive = true
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 14, weight: .semibold)
        let d = NSTextField(wrappingLabelWithString: detail)
        d.font = .systemFont(ofSize: 12)
        d.textColor = .secondaryLabelColor
        d.preferredMaxLayoutWidth = 330
        let text = NSStackView(views: [t, d])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Granted")
        check.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        check.contentTintColor = .systemGreen
        button.bezelStyle = .push
        let handler = ClosureTarget(action)
        button.target = handler
        button.action = #selector(ClosureTarget.fire)
        objc_setAssociatedObject(button, "handler", handler, .OBJC_ASSOCIATION_RETAIN)
        let row = NSStackView(views: [icon, text, NSView(), button, check])
        row.alignment = .centerY
        row.spacing = 12
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
        setGranted(false)
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }
    override var wantsUpdateLayer: Bool { true }
    required init?(coder: NSCoder) { fatalError() }

    func setGranted(_ g: Bool) {
        check.isHidden = !g
        button.isHidden = g
    }
}

final class ClosureTarget: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

/// First-run window with a card per permission, plus the bar attached to System Settings.
@MainActor
final class SetupWindowController: NSWindowController, NSWindowDelegate {
    private var axCard: PermissionCard!
    private var srCard: PermissionCard!
    private let loginCheck = NSButton(checkboxWithTitle: "Open Flick at login", target: nil, action: nil)
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)
    private let bar = SettingsBar()
    var requestScreenRecording: (@escaping @Sendable (Bool) -> Void) -> Void = { _ in }
    var onClose: () -> Void = {}

    init() {
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 360), styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.title = "Flick"
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self

        let title = NSTextField(labelWithString: "Welcome to Flick")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let sub = NSTextField(labelWithString: "Flick needs permission to switch windows and show previews.")
        sub.textColor = .secondaryLabelColor
        axCard = PermissionCard(symbol: "keyboard", title: Permissions.accessibilityName,
                                detail: "Lets Flick respond to \(Settings.trigger.label) and bring windows forward. " + Permissions.accessibilityHelp,
                                buttonTitle: "Open System Settings") { [weak self] in self?.openAccessibility() }
        srCard = PermissionCard(symbol: "rectangle.dashed.badge.record", title: "Screen Recording",
                                detail: "Lets Flick show a preview of each window. Previews are never saved or sent anywhere.",
                                buttonTitle: "Request Access") { [weak self] in self?.openScreenRecording() }
        loginCheck.state = Settings.wantsLaunchAtLogin ? .on : .off
        loginCheck.target = self
        loginCheck.action = #selector(loginToggled)
        doneButton.bezelStyle = .push
        doneButton.keyEquivalent = "\r"
        doneButton.target = self
        doneButton.action = #selector(done)
        let bottom = NSStackView(views: [loginCheck, NSView(), doneButton])
        let stack = NSStackView(views: [title, sub, axCard, srCard, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 40, left: 28, bottom: 22, right: 28)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            axCard.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -56),
            srCard.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -56),
            bottom.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -56),
        ])
        w.contentView = content
        w.setContentSize(content.fittingSize)
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        refresh()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()  // Activation alone can be refused for a menu bar app.
    }

    /// Called on a timer by the app delegate, also while this window is hidden.
    func refresh() {
        let ax = Permissions.accessibility, sr = Permissions.screenRecording
        axCard.setGranted(ax)
        srCard.setGranted(sr)
        doneButton.title = ax && sr ? "Done" : "Not Now"
        if bar.isShowing {
            if (bar.purpose == .accessibility && ax) || (bar.purpose == .screenRecording && sr) { bar.hide() }
        }
    }

    private func openAccessibility() {
        NSWorkspace.shared.open(Permissions.accessibilityURL)
        bar.show(.accessibility)
    }

    private func openScreenRecording() {
        if !Settings.screenRecordingRequested {
            // Requesting SCShareableContent shows the system prompt. Open System Settings only if it didn't.
            Settings.screenRecordingRequested = true
            requestScreenRecording { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !Permissions.screenRecording, !Self.systemPromptVisible() else { return }
                    NSWorkspace.shared.open(Permissions.screenRecordingURL)
                    self.bar.show(.screenRecording)
                }
            }
        } else {
            NSWorkspace.shared.open(Permissions.screenRecordingURL)
            bar.show(.screenRecording)
        }
    }

    private static func systemPromptVisible() -> Bool {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return raw.contains { d in
            let owner = d[kCGWindowOwnerName as String] as? String ?? ""
            return ["universalAccessAuthWarn", "UserNotificationCenter", "SecurityAgent", "TCCPromptService"].contains(owner)
        }
    }

    @objc private func loginToggled() { Settings.wantsLaunchAtLogin = loginCheck.state == .on }

    @objc private func done() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        // Apply Launch at login however setup closes.
        Settings.launchAtLogin = Settings.wantsLaunchAtLogin
        Settings.setupDone = true
        bar.hide()
        onClose()
    }
}

/// A bar that sits against the bottom of the System Settings window, with an app icon to drag into its list.
@MainActor
final class SettingsBar {
    enum Purpose { case accessibility, screenRecording }
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var timer: Timer?
    private(set) var purpose: Purpose = .accessibility
    var isShowing: Bool { timer != nil }

    init() {
        panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 400, height: 64), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        let glass = NSGlassEffectView()
        glass.cornerRadius = 18
        let icon = DragIconView()
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let row = NSStackView(views: [icon, label])
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        glass.contentView = row
        panel.contentView = glass
    }

    func show(_ purpose: Purpose) {
        self.purpose = purpose
        label.stringValue = purpose == .accessibility && Permissions.usesProtectionOverride
            ? "Click Add, choose Flick, then choose Override System Protections."
            : "Drag this icon into the list above, then turn on Flick."
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        follow()
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        panel.orderOut(nil)
    }

    private func follow() {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let d = raw.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "System Settings" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
              let b = d[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else {
            panel.orderOut(nil); return
        }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let h: CGFloat = 64
        var frame = CGRect(x: r.minX, y: primaryH - r.maxY - h - 6, width: max(r.width, 380), height: h)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main, frame.minY < screen.visibleFrame.minY {
            frame.origin.y = primaryH - r.maxY + 6  // No room below: sit inside the window's bottom edge.
        }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

/// The app icon, draggable as a file into System Settings' lists.
@MainActor
final class DragIconView: NSView, NSDraggingSource {
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 44).isActive = true
        heightAnchor.constraint(equalToConstant: 44).isActive = true
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    private var icon: NSImage { NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }

    override func draw(_ dirtyRect: NSRect) { icon.draw(in: bounds) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
