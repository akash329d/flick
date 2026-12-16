import AppKit

/// Flick's mark at menu bar size: a window flicking in front of another. A template image, so macOS tints it.
enum MenuBarIcon {
    static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 16), flipped: false) { _ in
            NSColor.black.set()
            // The window behind, as an outline.
            let back = NSBezierPath(roundedRect: CGRect(x: 6.4, y: 7.2, width: 11.2, height: 8.0), xRadius: 2, yRadius: 2)
            back.lineWidth = 1.3
            back.stroke()
            // A gap around the front window, then the window itself.
            let front = CGRect(x: 11.4, y: 0.8, width: 10.4, height: 8.0)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(roundedRect: front.insetBy(dx: -1.4, dy: -1.4), xRadius: 3.2, yRadius: 3.2).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSBezierPath(roundedRect: front, xRadius: 2, yRadius: 2).fill()
            // Motion lines.
            for (y, x0) in [(2.4, 1.2), (5.0, 3.6)] as [(CGFloat, CGFloat)] {
                let line = NSBezierPath()
                line.move(to: CGPoint(x: x0, y: y))
                line.line(to: CGPoint(x: 8.6, y: y))
                line.lineWidth = 1.4
                line.lineCapStyle = .round
                line.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Flick"
        return image
    }
}
