// Renders Resources/AppIcon.icns: Flick's menu bar mark in white on a blue gradient.
// swiftc -o /tmp/make-icon scripts/make-icon/main.swift Sources/Flick/MenuBarIcon.swift && /tmp/make-icon Resources
import AppKit

let out = CommandLine.arguments[1]
let set = out + "/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
let mark = MenuBarIcon.make()

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // The standard macOS icon shape: 80% of the canvas, centered.
    let r = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSGradient(colors: [NSColor(calibratedRed: 0.20, green: 0.45, blue: 1, alpha: 1),
                        NSColor(calibratedRed: 0.45, green: 0.25, blue: 0.95, alpha: 1)])!
        .draw(in: NSBezierPath(roundedRect: r, xRadius: s * 0.18, yRadius: s * 0.18), angle: -60)
    // The mark, tinted white, 60% of the icon's width.
    let w = s * 0.6, h = w * mark.size.height / mark.size.width
    let white = NSImage(size: NSSize(width: w, height: h), flipped: false) { rr in
        mark.draw(in: rr)
        NSColor.white.set()
        rr.fill(using: .sourceAtop)
        return true
    }
    white.draw(in: CGRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(set)/icon_\(name).png"))
}
