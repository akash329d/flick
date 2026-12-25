import AppKit
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let switcher = Switcher()
    private var setup: SetupWindowController?
    private var settings: SettingsWindowController?
    private var permissionTimer: Timer?
    private var started = false
    private var terminateSignal: DispatchSourceSignal?
    private var permissionsItem: NSMenuItem!
    /// Checks daily if the user agrees when asked. Installing always takes a click (SUAllowsAutomaticUpdates is off).
    private lazy var updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `kill` and `pkill` go through the normal quit, so the system ⌘Tab gets turned back on.
        signal(SIGTERM, SIG_IGN)
        terminateSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminateSignal?.setEventHandler { NSApp.terminate(nil) }
        terminateSignal?.resume()

        // Key equivalents in Settings and setup come from the main menu, even with no menu bar shown.
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit Flick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let mainMenu = NSMenu()
        mainMenu.addItem(withTitle: "Flick", action: nil, keyEquivalent: "").submenu = appMenu
        NSApp.mainMenu = mainMenu

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.make()
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                     keyEquivalent: "").target = updater
        // Shown only while a permission is missing: the way back after Not Now or a revoke.
        permissionsItem = menu.addItem(withTitle: "Grant Permissions…", action: #selector(openSetup), keyEquivalent: "")
        permissionsItem.target = self
        if LatencyLog.enabled {  // A developer tool: hold Option to reveal it.
            let log = NSMenuItem(title: "Show Latency Log", action: #selector(openLog), keyEquivalent: "")
            log.target = self
            log.isAlternate = true
            log.keyEquivalentModifierMask = .option
            menu.addItem(log)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Flick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        checkPermissions()
        // Keep checking, also while setup is hidden.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPermissions() }
        }
        if !Permissions.accessibility || !Permissions.screenRecording || !Settings.setupDone { openSetup() }
    }

    private func checkPermissions() {
        if !started && Permissions.accessibility {
            started = switcher.start()
        }
        let screenRecording = Permissions.screenRecording
        switcher.enablePreviews(screenRecording)
        permissionsItem.isHidden = Permissions.accessibility && screenRecording
        setup?.refresh()
        // All set: check rarely, and let macOS group the wakeups with others.
        if started && screenRecording && setup?.window?.isVisible != true && permissionTimer?.timeInterval != 5 {
            permissionTimer?.invalidate()
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkPermissions() }
            }
            permissionTimer?.tolerance = 1
        }
    }

    @objc func openSetup() {
        if setup == nil {
            let s = SetupWindowController()
            let engine = switcher.previews.engine
            s.requestScreenRecording = { done in engine.requestAccess(done) }
            setup = s
        }
        setup?.show()
    }

    @objc func openSettings() {
        if settings == nil { settings = SettingsWindowController(updater: updater) }
        settings?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        SkyLight.setSystemCommandTab(true)
    }

    /// Opening Flick again from Finder or Spotlight shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    @objc func openLog() { NSWorkspace.shared.open(LatencyLog.url) }
}

extension AppDelegate: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    /// Sparkle asks once whether to check automatically. Wait for a launch after setup is done.
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        Settings.setupDone && Permissions.accessibility
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A menu bar app's update window opens behind other apps: bring it forward, without taking keyboard focus.
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        DispatchQueue.main.async { NSApp.orderedWindows.first?.orderFrontRegardless() }
    }
}
