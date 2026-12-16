import AppKit

/// Flick's mark: the switcher in miniature, a panel of window tiles with one selected.
/// A template image, so macOS tints it for light and dark menu bars.
enum MenuBarIcon {
    static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 17, height: 16), flipped: false) { _ in
            func tile(_ x: CGFloat, _ y: CGFloat) -> NSBezierPath {
                NSBezierPath(roundedRect: CGRect(x: x, y: y, width: 4.6, height: 3.8), xRadius: 1, yRadius: 1)
            }
            let panel = NSBezierPath(roundedRect: CGRect(x: 0.65, y: 0.65, width: 15.7, height: 14.7), xRadius: 3.6, yRadius: 3.6)
            panel.lineWidth = 1.3
            NSColor.black.setStroke()
            panel.stroke()
            NSColor.black.withAlphaComponent(0.4).setFill()
            for (x, y) in [(9.0, 8.4), (3.4, 3.8), (9.0, 3.8)] as [(CGFloat, CGFloat)] { tile(x, y).fill() }
            NSColor.black.setFill()
            tile(3.4, 8.4).fill()  // The selected window.
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Flick"
        return image
    }
}
