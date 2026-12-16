// Renders Resources/AppIcon.icns once: two overlapping window tiles on an accent gradient.
import AppKit
let out = CommandLine.arguments[1]
let set = out + "/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
for (name, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = CGRect(x: s*0.1, y: s*0.1, width: s*0.8, height: s*0.8)
    NSGradient(colors: [NSColor(calibratedRed: 0.20, green: 0.45, blue: 1, alpha: 1), NSColor(calibratedRed: 0.45, green: 0.25, blue: 0.95, alpha: 1)])!
        .draw(in: NSBezierPath(roundedRect: r, xRadius: s*0.18, yRadius: s*0.18), angle: -60)
    func tile(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat) {
        NSColor(white: 1, alpha: a).setFill()
        NSBezierPath(roundedRect: CGRect(x: s*x, y: s*y, width: s*0.38, height: s*0.30), xRadius: s*0.05, yRadius: s*0.05).fill()
    }
    tile(0.20, 0.42, 0.55); tile(0.42, 0.28, 0.95)
    NSColor.white.setStroke()
    let ring = NSBezierPath(roundedRect: CGRect(x: s*0.39, y: s*0.25, width: s*0.44, height: s*0.36), xRadius: s*0.07, yRadius: s*0.07)
    ring.lineWidth = max(1, s*0.022); ring.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(set)/icon_\(name).png"))
}
