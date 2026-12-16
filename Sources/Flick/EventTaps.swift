import AppKit
import Carbon.HIToolbox
import SwitcherCore

/// Keyboard and mouse event taps on the main run loop. The keyboard tap is always on; the mouse tap only
/// while the switcher (or its picture) is up, so clicks elsewhere cost nothing.
@MainActor
final class EventTaps {
    var onKey: ((CGEventType, CGEvent) -> Bool)?
    var onMouse: ((CGEventType, CGEvent) -> Bool)?

    private var keyTap: CFMachPort?
    private var keySource: CFRunLoopSource?
    private var mouseTap: CFMachPort?
    private var mouseSource: CFRunLoopSource?
    private var watchdog: Timer?
    private(set) var mouseEnabled = false

    func start() -> Bool {
        guard createKeyTap() else { return false }
        createMouseTap()
        watchdog?.invalidate()
        // Sleep or a user switch can invalidate a tap without notice.
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        return true
    }

    var isRunning: Bool { keyTap.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func check() {
        if let t = keyTap, !CFMachPortIsValid(t) { teardown(key: true); _ = createKeyTap() }
        else if let t = keyTap, !CGEvent.tapIsEnabled(tap: t) { CGEvent.tapEnable(tap: t, enable: true) }
        if let t = mouseTap, !CFMachPortIsValid(t) { teardown(key: false); createMouseTap() }
    }

    func setMouseEnabled(_ on: Bool) {
        guard on != mouseEnabled else { return }
        mouseEnabled = on
        if let t = mouseTap { CGEvent.tapEnable(tap: t, enable: on) }
    }

    private func createKeyTap() -> Bool {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: keyCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        keyTap = tap
        keySource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), keySource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func createMouseTap() {
        var mask: CGEventMask = 0
        for t: CGEventType in [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown,
                               .otherMouseUp, .mouseMoved, .leftMouseDragged, .scrollWheel] {
            mask |= 1 << t.rawValue
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: mouseCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }
        mouseTap = tap
        mouseSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), mouseSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: mouseEnabled)
    }

    private func teardown(key: Bool) {
        if key {
            if let s = keySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
            keyTap = nil; keySource = nil
        } else {
            if let s = mouseSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
            mouseTap = nil; mouseSource = nil
        }
    }

    fileprivate func reenable(key: Bool) {
        if key, let t = keyTap { CGEvent.tapEnable(tap: t, enable: true) }
        if !key, let t = mouseTap, mouseEnabled { CGEvent.tapEnable(tap: t, enable: true) }
    }
}

private let keyCallback: CGEventTapCallBack = { _, type, event, refcon in
    let taps = Unmanaged<EventTaps>.fromOpaque(refcon!).takeUnretainedValue()
    nonisolated(unsafe) let e = event
    let swallow = MainActor.assumeIsolated { () -> Bool in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            taps.reenable(key: true)
            return false
        }
        return taps.onKey?(type, e) == true
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

private let mouseCallback: CGEventTapCallBack = { _, type, event, refcon in
    let taps = Unmanaged<EventTaps>.fromOpaque(refcon!).takeUnretainedValue()
    nonisolated(unsafe) let e = event
    let swallow = MainActor.assumeIsolated { () -> Bool in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            taps.reenable(key: false)
            return false
        }
        return taps.onMouse?(type, e) == true
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Maps hardware key codes to switcher keys, using the current keyboard layout for letters.
@MainActor
enum KeyMap {
    private static var cache: [UInt16: Character?] = [:]

    /// Called when the input source changes.
    static func resetLayout() { cache = [:] }

    /// The key above Tab: ` on ANSI keyboards, § on ISO ones.
    static let aboveTab = UInt16(KBGetLayoutType(Int16(LMGetKbdType())) == kKeyboardISO ? kVK_ISO_Section : kVK_ANSI_Grave)

    static func key(_ code: UInt16) -> Key {
        if code == aboveTab { return .aboveTab }
        switch Int(code) {
        case kVK_Tab: return .tab
        case kVK_LeftArrow: return .left
        case kVK_RightArrow: return .right
        case kVK_UpArrow: return .up
        case kVK_DownArrow: return .down
        case kVK_Return, kVK_ANSI_KeypadEnter: return .returnKey
        case kVK_Space: return .space
        case kVK_Escape: return .escape
        case kVK_Delete: return .delete
        case kVK_ForwardDelete: return .forwardDelete
        default:
            if let c = character(code) { return .character(c) }
            return .other
        }
    }

    static func mods(_ flags: CGEventFlags) -> Mods {
        var m: Mods = []
        if flags.contains(.maskShift) { m.insert(.shift) }
        if flags.contains(.maskControl) { m.insert(.control) }
        if flags.contains(.maskAlternate) { m.insert(.option) }
        if flags.contains(.maskCommand) { m.insert(.command) }
        return m
    }

    /// The character the key types with no modifiers, so Option+W is still "w" on any layout.
    private static func character(_ code: UInt16) -> Character? {
        if let c = cache[code] { return c }
        let c = translate(code)
        cache[code] = c
        return c
    }

    private static func translate(_ code: UInt16) -> Character? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        guard let dataPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(dataPtr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var len = 0
        let status = bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
        }
        guard status == noErr, len > 0, let s = String(utf16CodeUnits: chars, count: len).lowercased().first,
              !s.isWhitespace, s.unicodeScalars.allSatisfy({ $0.value >= 32 })
        else { return nil }
        return s
    }
}
