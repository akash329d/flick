import ApplicationServices
import CoreGraphics
import Darwin

// Private calls, declared from what is publicly documented by projects such as AltTab.
// Symbols in frameworks we already link use @_silgen_name; SkyLight-only ones are looked up at run time.

typealias CGSConnectionID = UInt32

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> CGSConnectionID

@_silgen_name("CGSGetWindowBounds")
func CGSGetWindowBounds(_ cid: CGSConnectionID, _ wid: CGWindowID, _ frame: inout CGRect) -> CGError

/// Spaces a window is on. Mask 0x7 = all spaces (current, other, user).
@_silgen_name("CGSCopySpacesForWindows")
func CGSCopySpacesForWindows(_ cid: CGSConnectionID, _ mask: Int32, _ wids: CFArray) -> Unmanaged<CFArray>?

@_silgen_name("_AXUIElementGetWindow") @discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: inout CGWindowID) -> AXError

/// Builds an AXUIElement from a remote token: how windows on other desktops are found, since AX omits them.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

/// Marked unavailable in Swift, but public C API.
@_silgen_name("CGWindowListCreate")
func _CGWindowListCreate(_ option: UInt32, _ relativeToWindow: CGWindowID) -> Unmanaged<CFArray>?

@_silgen_name("GetProcessForPID") @discardableResult
func GetProcessForPID(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

enum SkyLight {
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEvent = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError

    private nonisolated(unsafe) static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let setFront: SetFront? = handle.flatMap { dlsym($0, "_SLPSSetFrontProcessWithOptions") }
        .map { unsafeBitCast($0, to: SetFront.self) }
    private static let postEvent: PostEvent? = handle.flatMap { dlsym($0, "SLPSPostEventRecordTo") }
        .map { unsafeBitCast($0, to: PostEvent.self) }

    private typealias SetHotKey = @convention(c) (Int32, Bool) -> CGError
    private static let setHotKey: SetHotKey? = handle.flatMap { dlsym($0, "CGSSetSymbolicHotKeyEnabled") }
        .map { unsafeBitCast($0, to: SetHotKey.self) }

    /// Turns the system's ⌘Tab, Shift-⌘Tab and ⌘` switching on or off. macOS handles them before any event tap,
    /// and the setting outlives this process, so it must be turned back on before Flick exits.
    static func setSystemCommandTab(_ enabled: Bool) {
        for id: Int32 in [1, 2, 6] { _ = setHotKey?(id, enabled) }
    }

    /// kCPSUserGenerated: other modes measured no faster.
    static let userGenerated: UInt32 = 0x200

    /// Brings `pid` forward with `wid` as its key window, without waiting for the app.
    static func focus(pid: pid_t, wid: CGWindowID) {
        var psn = ProcessSerialNumber()
        GetProcessForPID(pid, &psn)
        _ = setFront?(&psn, wid, userGenerated)
        // Make the window key: two synthetic event records, as the window server would send.
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        var w = wid
        withUnsafeBytes(of: &w) { raw in for i in 0..<4 { bytes[0x3c + i] = raw[i] } }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = bytes.withUnsafeMutableBufferPointer { postEvent?(&psn, $0.baseAddress!) }
        bytes[0x08] = 0x02
        _ = bytes.withUnsafeMutableBufferPointer { postEvent?(&psn, $0.baseAddress!) }
    }

    static var available: Bool { setFront != nil && postEvent != nil }
}

enum WindowServer {
    static let cid = CGSMainConnectionID()

    static func spaces(of wid: CGWindowID) -> [UInt64] {
        let arr = [NSNumber(value: wid)] as CFArray
        guard let r = CGSCopySpacesForWindows(cid, 0x7, arr)?.takeRetainedValue() as? [NSNumber] else { return [] }
        return r.map(\.uint64Value)
    }

    static func bounds(of wid: CGWindowID) -> CGRect? {
        var r = CGRect.zero
        return CGSGetWindowBounds(cid, wid, &r) == .success ? r : nil
    }
}

import Foundation
