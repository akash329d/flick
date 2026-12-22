import AppKit
import ServiceManagement
import SwitcherCore

enum Theme: String, CaseIterable {
    case system, light, dark
    var label: String { switch self { case .system: "Automatic"; case .light: "Light"; case .dark: "Dark" } }
}

enum TriggerKey: String, CaseIterable {
    case command, option, control
    var mods: Mods { switch self { case .option: .option; case .command: .command; case .control: .control } }
    /// Shortcut as macOS menus show it.
    var label: String { switch self { case .command: "⌘Tab"; case .option: "⌥Tab"; case .control: "⌃Tab" } }
    var name: String { switch self { case .command: "Command"; case .option: "Option"; case .control: "Control" } }
    /// Held with the trigger to keep the switcher open after release.
    var stayOpenName: String { self == .control ? "Option" : "Control" }
}

/// UserDefaults-backed preferences. Read on the main thread only.
@MainActor
enum Settings {
    private static let d = UserDefaults.standard
    static let changed = Notification.Name("SettingsChanged")

    static var trigger: TriggerKey {
        get { TriggerKey(rawValue: d.string(forKey: "trigger") ?? "") ?? .command }
        set { d.set(newValue.rawValue, forKey: "trigger"); post() }
    }
    static var shiftTapGoesBack: Bool {
        get { d.bool(forKey: "shiftTapGoesBack") }
        set { d.set(newValue, forKey: "shiftTapGoesBack"); post() }
    }
    static var size: SizePreset {
        get { SizePreset(rawValue: d.string(forKey: "size") ?? "") ?? .medium }
        set { d.set(newValue.rawValue, forKey: "size"); post() }
    }
    static var theme: Theme {
        get { Theme(rawValue: d.string(forKey: "theme") ?? "") ?? .system }
        set { d.set(newValue.rawValue, forKey: "theme"); post() }
    }
    /// Milliseconds between the first Tab and the panel appearing. A quicker tap switches with no panel.
    static var revealDelay: Int {
        get { d.object(forKey: "revealDelay") as? Int ?? 50 }
        set { d.set(newValue, forKey: "revealDelay"); post() }
    }
    static var excludedBundleIDs: [String] {
        get { d.stringArray(forKey: "excluded") ?? [] }
        set { d.set(newValue, forKey: "excluded"); post() }
    }
    static var launchAtLogin: Bool {
        get { [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { NSLog("Flick: launch at login: \(error)") }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            post()
        }
    }
    /// What setup has done so far, kept because macOS may offer to Quit & Reopen halfway through.
    static var setupDone: Bool {
        get { d.bool(forKey: "setupDone") }
        set { d.set(newValue, forKey: "setupDone") }
    }
    static var wantsLaunchAtLogin: Bool {
        get { d.object(forKey: "wantsLaunchAtLogin") as? Bool ?? true }
        set { d.set(newValue, forKey: "wantsLaunchAtLogin") }
    }
    static var screenRecordingRequested: Bool {
        get { d.bool(forKey: "srRequested") }
        set { d.set(newValue, forKey: "srRequested") }
    }

    private static func post() { NotificationCenter.default.post(name: changed, object: nil) }
}
