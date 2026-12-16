import ApplicationServices
import CoreGraphics

/// AXUIElement is thread-safe to message but not marked Sendable; this lets it cross queues.
struct AXRef: @unchecked Sendable, Hashable {
    let el: AXUIElement
    static func == (a: AXRef, b: AXRef) -> Bool { CFEqual(a.el, b.el) }
    func hash(into h: inout Hasher) { h.combine(CFHash(el)) }
}

extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &v) == .success ? v : nil
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }
    func bool(_ attribute: String) -> Bool? { (value(attribute) as? NSNumber)?.boolValue }

    func element(_ attribute: String) -> AXUIElement? {
        guard let v = value(attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXUIElement] {
        guard let v = value(attribute) as? [AnyObject] else { return [] }
        return v.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    var windowID: CGWindowID? {
        var wid: CGWindowID = 0
        return _AXUIElementGetWindow(self, &wid) == .success && wid != 0 ? wid : nil
    }

    /// Reads the attributes a tile needs in one round trip.
    func windowAttributes() -> (subrole: String?, title: String?, minimized: Bool, fullscreen: Bool, frame: CGRect?)? {
        let names = [kAXSubroleAttribute, kAXTitleAttribute, kAXMinimizedAttribute, "AXFullScreen",
                     kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, names, [], &out) == .success,
              let vals = out as? [AnyObject], vals.count == 6 else { return nil }
        func axValue(_ o: AnyObject) -> AXValue? {
            CFGetTypeID(o) == AXValueGetTypeID() ? (o as! AXValue) : nil
        }
        var frame: CGRect?
        if let p = axValue(vals[4]), let s = axValue(vals[5]) {
            var pt = CGPoint.zero, sz = CGSize.zero
            if AXValueGetType(p) == .cgPoint, AXValueGetType(s) == .cgSize,
               AXValueGetValue(p, .cgPoint, &pt), AXValueGetValue(s, .cgSize, &sz) {
                frame = CGRect(origin: pt, size: sz)
            }
        }
        return (vals[0] as? String, vals[1] as? String,
                (vals[2] as? NSNumber)?.boolValue ?? false,
                (vals[3] as? NSNumber)?.boolValue ?? false, frame)
    }
}

import Foundation
