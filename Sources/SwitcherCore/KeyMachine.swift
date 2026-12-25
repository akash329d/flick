/// Modifier keys, independent of CGEventFlags so the logic is testable.
public struct Mods: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = Mods(rawValue: 1 << 0)
    public static let control = Mods(rawValue: 1 << 1)
    public static let option = Mods(rawValue: 1 << 2)
    public static let command = Mods(rawValue: 1 << 3)
}

public enum Key: Equatable, Sendable {
    case tab, left, right, up, down
    case aboveTab        // ` on US keyboards: the trigger plus this shows only the current app's windows.
    case returnKey, space, escape
    case delete          // Backspace
    case forwardDelete
    case character(Character)  // Unmodified character of the key on the current layout, lowercased.
    case other
}

public struct KeyEvent: Sendable {
    public enum Kind: Sendable { case down, up, flags }
    public var kind: Kind
    public var code: UInt16
    public var key: Key
    public var mods: Mods
    public var isRepeat: Bool

    public init(_ kind: Kind, code: UInt16 = 0, key: Key = .other, mods: Mods = [], isRepeat: Bool = false) {
        self.kind = kind; self.code = code; self.key = key; self.mods = mods; self.isRepeat = isRepeat
    }
}

public enum KeyAction: Equatable, Sendable {
    case open(reverse: Bool, stayOpen: Bool, appOnly: Bool = false)
    case move(Direction)
    case commit
    case cancel
    case closeSelected
    case quitSelected
    case startSearch
    case query(String)
    /// A system screenshot shortcut was passed on; clicks on its UI must reach it.
    case screenshotShortcut
}

public struct KeyResult: Equatable, Sendable {
    /// Whether to swallow the event so no app receives it.
    public var consume: Bool
    public var actions: [KeyAction]
    public static let pass = KeyResult(consume: false, actions: [])
    public static let swallow = KeyResult(consume: true, actions: [])
    static func swallow(_ a: KeyAction...) -> KeyResult { KeyResult(consume: true, actions: a) }
}

/// The keyboard half of the switcher, as a pure state machine.
public struct KeyMachine: Sendable {
    public struct Config: Sendable {
        /// The modifier held with Tab: Option by default.
        public var trigger: Mods = .option
        public var voiceOverOn = false
        /// Pressing Shift steps back at once, without waiting for Tab or for its release.
        public var shiftTapGoesBack = false
        public init(trigger: Mods = .option, voiceOverOn: Bool = false, shiftTapGoesBack: Bool = false) {
            self.trigger = trigger; self.voiceOverOn = voiceOverOn; self.shiftTapGoesBack = shiftTapGoesBack
        }
        /// Held together with the trigger to keep the panel open after release (Ctrl+Option+Tab).
        var stayOpenModifier: Mods { trigger == .control ? .option : .control }
    }

    public var config: Config
    public private(set) var active = false
    public private(set) var stayOpen = false
    public private(set) var searching = false
    /// A search was started during this session: Backspace then edits the query and needs the trigger to close.
    public private(set) var searchUsed = false
    public private(set) var query = ""
    /// Opened with the key above Tab: that key then steps forward through the app's windows, as Tab does.
    private var appOnly = false
    /// Shift just stepped back: if Shift-Tab follows, its first step is already done.
    private var shiftStepped = false
    private var lastMods: Mods = []
    /// Set by the app once the panel is visible. Before that, W, Q and Delete do nothing.
    public var visible = false
    /// Keys whose key-down we swallowed and that are still held: their repeats and key-up are swallowed too.
    public private(set) var held: Set<UInt16> = []

    public init(config: Config = Config()) { self.config = config }

    /// Keys the switcher itself uses while it is open.
    static let switcherKeys: [Key] = [.tab, .aboveTab, .left, .right, .up, .down, .returnKey, .escape, .delete, .forwardDelete,
                                      .character("w"), .character("q"), .character("s")]

    /// Ends a session from outside (click on a tile, click outside, another app came forward…).
    public mutating func end() {
        active = false; stayOpen = false; searching = false; searchUsed = false; query = ""; visible = false
        appOnly = false; shiftStepped = false
    }

    public mutating func handle(_ e: KeyEvent) -> KeyResult {
        defer { lastMods = e.mods }
        switch e.kind {
        case .flags: return flags(e)
        case .up:
            if held.remove(e.code) != nil { return .swallow }
            return .pass
        case .down:
            if active { return activeDown(e) }
            if held.contains(e.code) {
                if e.isRepeat { return .swallow }   // e.g. a held Return after switching must not reach the new window.
                held.remove(e.code)
            }
            return idleDown(e)
        }
    }

    private mutating func flags(_ e: KeyEvent) -> KeyResult {
        guard active else { return .pass }
        if !stayOpen && !e.mods.contains(config.trigger) {
            end()
            return KeyResult(consume: false, actions: [.commit])
        }
        // While searching, Shift is for typing.
        guard config.shiftTapGoesBack, !searching, e.mods.contains(.shift), !lastMods.contains(.shift) else { return .pass }
        shiftStepped = true
        return KeyResult(consume: false, actions: [.move(.previous)])
    }

    private mutating func idleDown(_ e: KeyEvent) -> KeyResult {
        guard e.key == .tab || e.key == .aboveTab, e.mods.contains(config.trigger) else { return .pass }
        let extra = e.mods.subtracting(config.trigger).subtracting(.shift)
        let stay = config.stayOpenModifier
        if extra.isEmpty {
            return open(e, stayOpen: false)
        }
        if extra == stay {
            // Ctrl+Option is VoiceOver's modifier: leave Ctrl+Option+Tab to VoiceOver while it runs.
            if config.voiceOverOn && Mods([config.trigger, stay]) == [.option, .control] { return .pass }
            return open(e, stayOpen: true)
        }
        return .pass
    }

    private mutating func open(_ e: KeyEvent, stayOpen: Bool) -> KeyResult {
        appOnly = e.key == .aboveTab
        active = true
        self.stayOpen = stayOpen
        searching = false; searchUsed = false; query = ""; visible = false
        held.insert(e.code)
        return .swallow(.open(reverse: e.mods.contains(.shift), stayOpen: stayOpen, appOnly: appOnly))
    }

    private mutating func activeDown(_ e: KeyEvent) -> KeyResult {
        var result = activeDownResult(e)
        if shiftStepped && e.mods.contains(.shift) && result.actions == [.move(.previous)] { result.actions = [] }
        shiftStepped = false
        if result.consume { held.insert(e.code) }
        return result
    }

    private mutating func activeDownResult(_ e: KeyEvent) -> KeyResult {
        let mods = e.mods
        let triggerHeld = mods.contains(config.trigger)

        // System shortcuts keep working with the switcher up, whatever the trigger.
        if mods.contains(.command) {
            if mods.contains(.shift), case .character(let c) = e.key, "345".contains(c) {
                return KeyResult(consume: false, actions: [.screenshotShortcut])  // Cmd+Shift+3/4/5
            }
            if mods.contains(.control), e.key == .character("q") {
                end()
                return KeyResult(consume: false, actions: [.cancel])           // Ctrl+Cmd+Q locks the screen.
            }
        }

        // Other Command shortcuts, when Command isn't the trigger.
        if config.trigger != .command, mods.contains(.command) {
            if e.key == .character("w") || e.key == .character("q") { return .swallow }
            if stayOpen {
                // A stay-open panel would swallow typing meant elsewhere: give up on any shortcut and pass it on.
                end()
                return KeyResult(consume: false, actions: [.cancel])
            }
            return .pass
        }

        // With Command as the trigger, a stay-open panel still gives way to shortcuts such as Cmd+Space.
        if config.trigger == .command, stayOpen, mods.contains(.command), !Self.switcherKeys.contains(e.key) {
            end()
            return KeyResult(consume: false, actions: [.cancel])
        }

        switch e.key {
        case .tab:
            return .swallow(.move(mods.contains(.shift) ? .previous : .next))
        case .aboveTab:
            // As in the system switcher, this key steps back; in a session it opened, it steps through the app.
            let back = appOnly == mods.contains(.shift)
            return .swallow(.move(back ? .previous : .next))
        case .left: return .swallow(.move(.left))
        case .right: return .swallow(.move(.right))
        case .up: return .swallow(.move(.up))
        case .down: return .swallow(.move(.down))
        default: break
        }

        // Keys below act once per press: drop their repeats.
        if e.isRepeat { return .swallow }

        switch e.key {
        case .returnKey:
            end(); return .swallow(.commit)
        case .escape:
            end(); return .swallow(.cancel)
        case .space:
            if searching && !query.isEmpty { query.append(" "); return .swallow(.query(query)) }
            end(); return .swallow(.commit)
        case .forwardDelete:
            return visible ? .swallow(.closeSelected) : .swallow
        case .delete:
            if searchUsed && !triggerHeld {
                guard !query.isEmpty else { return .swallow }
                query.removeLast()
                return .swallow(.query(query))
            }
            return visible ? .swallow(.closeSelected) : .swallow
        case .character(let c):
            // W and Q do nothing with an extra modifier other than Shift.
            let extra = mods.subtracting(config.trigger).subtracting(.shift)
            if searching && !triggerHeld && extra.isEmpty {
                query.append(c)
                return .swallow(.query(query))
            }
            if !extra.isEmpty { return .swallow }
            switch c {
            case "w": return visible ? .swallow(.closeSelected) : .swallow
            case "q": return visible ? .swallow(.quitSelected) : .swallow
            case "s":
                guard !searching else { return .swallow }
                searching = true; searchUsed = true; stayOpen = true
                return .swallow(.startSearch)
            default: return .swallow
            }
        default:
            return .swallow  // Unbound keys go nowhere while the switcher is up.
        }
    }
}

public enum Search {
    /// Indices of items whose title or app name contains every word of the query, case-insensitively.
    public static func filter(_ items: [(title: String, app: String)], query: String) -> [Int] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return Array(items.indices) }
        return items.indices.filter { i in
            let hay = (items[i].title + " " + items[i].app).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }
}
