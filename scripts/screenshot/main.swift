// Draws the README screenshot off screen: Flick's real tiles and layout, with made-up windows on a made-up
// background, so nothing from the Mac it runs on appears. See scripts/screenshot/run.sh.
import AppKit
import CoreImage
import SwitcherCore

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "screenshot.png"
let dark = CommandLine.arguments.contains("--dark")
let scale: CGFloat = 2

// MARK: Made-up windows

struct Fake { var app: String, path: String, title: String, size: CGSize, kind: Kind }
enum Kind { case notes, browser, terminal, finder, mail, music }

let fakes: [Fake] = [
    Fake(app: "Notes", path: "/System/Applications/Notes.app", title: "Trip ideas", size: CGSize(width: 900, height: 620), kind: .notes),
    Fake(app: "Safari", path: "com.apple.Safari", title: "Flick on GitHub", size: CGSize(width: 1200, height: 780), kind: .browser),
    Fake(app: "Terminal", path: "/System/Applications/Utilities/Terminal.app", title: "~/projects/flick", size: CGSize(width: 820, height: 520), kind: .terminal),
    Fake(app: "Finder", path: "/System/Library/CoreServices/Finder.app", title: "Downloads", size: CGSize(width: 900, height: 560), kind: .finder),
    Fake(app: "Mail", path: "/System/Applications/Mail.app", title: "Inbox", size: CGSize(width: 1100, height: 720), kind: .mail),
    Fake(app: "Music", path: "/System/Applications/Music.app", title: "Albums", size: CGSize(width: 1000, height: 660), kind: .music),
]

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: NSColor, r: CGFloat = 4) {
    c.setFill(); NSBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
}

/// A plain window: title bar with the three buttons, then simple shapes standing in for content. y is up.
@MainActor func windowImage(_ f: Fake) -> CGImage? {
    Renderer.image(size: f.size, scale: 1, dark: dark) { b in
        let W = b.width, H = b.height, bar: CGFloat = 52
        let bg = f.kind == .terminal ? NSColor(white: 0.12, alpha: 1) : (dark ? NSColor(white: 0.17, alpha: 1) : .white)
        let ink = f.kind == .terminal || dark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.09)
        bg.setFill(); b.fill()
        rect(0, H - bar, W, bar, f.kind == .terminal ? NSColor(white: 0.18, alpha: 1) : (dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.95, alpha: 1)), r: 0)
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            c.setFill(); NSBezierPath(ovalIn: CGRect(x: 20 + CGFloat(i) * 22, y: H - bar / 2 - 7, width: 14, height: 14)).fill()
        }
        let top = H - bar
        switch f.kind {
        case .notes:
            rect(0, 0, 230, top, dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.965, alpha: 1), r: 0)
            for i in 0..<6 { rect(18, top - 40 - CGFloat(i) * 56, 190, 40, i == 0 ? NSColor.systemYellow.withAlphaComponent(0.45) : ink, r: 8) }
            rect(270, top - 70, 320, 26, ink.withAlphaComponent(0.35), r: 6)
            for i in 0..<9 { rect(270, top - 120 - CGFloat(i) * 34, CGFloat([560, 520, 590, 300, 540, 580, 470, 520, 260][i]), 14, ink) }
        case .browser:
            rect(160, H - bar / 2 - 13, W - 320, 26, ink, r: 13)
            rect(0, top - 300, W, 300, NSColor.systemIndigo.withAlphaComponent(0.75), r: 0)
            rect(80, top - 160, 420, 40, NSColor(white: 1, alpha: 0.9), r: 8)
            rect(80, top - 210, 300, 18, NSColor(white: 1, alpha: 0.6))
            for c in 0..<3 {
                let x = 80 + CGFloat(c) * 360
                rect(x, top - 560, 320, 210, ink, r: 12)
                rect(x, top - 600, 260, 16, ink)
            }
        case .terminal:
            let green = NSColor.systemGreen.withAlphaComponent(0.8), text = NSColor(white: 1, alpha: 0.55)
            for i in 0..<12 {
                let y = top - 40 - CGFloat(i) * 32
                rect(24, y, 18, 14, i % 4 == 0 ? green : text.withAlphaComponent(0.3))
                rect(52, y, CGFloat([420, 300, 520, 260, 380, 480, 200, 440, 330, 500, 280, 160][i]), 14, i % 4 == 0 ? green : text)
            }
        case .finder:
            rect(0, 0, 200, top, dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.965, alpha: 1), r: 0)
            for i in 0..<7 { rect(20, top - 40 - CGFloat(i) * 38, CGFloat([110, 90, 130, 100, 120, 80, 105][i]), 14, ink) }
            for r in 0..<3 { for c in 0..<5 {
                let x = 240 + CGFloat(c) * 128, y = top - 140 - CGFloat(r) * 150
                rect(x + 14, y, 72, 60, (r + c) % 3 == 0 ? NSColor.systemBlue.withAlphaComponent(0.7) : ink, r: 8)
                rect(x + 4, y - 26, 92, 12, ink)
            } }
        case .mail:
            rect(0, 0, 220, top, dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.965, alpha: 1), r: 0)
            for i in 0..<9 {
                let y = top - 90 - CGFloat(i) * 84
                if i == 0 { rect(220, y - 14, 360, 84, NSColor.systemBlue.withAlphaComponent(0.25), r: 0) }
                rect(240, y + 36, 160, 14, ink.withAlphaComponent(0.2))
                rect(240, y + 12, 300, 12, ink)
                rect(240, y - 6, 260, 12, ink)
            }
            rect(620, top - 80, 340, 26, ink.withAlphaComponent(0.25), r: 6)
            for i in 0..<10 { rect(620, top - 130 - CGFloat(i) * 32, CGFloat([420, 400, 440, 220, 430, 410, 380, 200, 420, 300][i]), 12, ink) }
        case .music:
            rect(0, 0, 210, top, dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.965, alpha: 1), r: 0)
            let colors: [NSColor] = [.systemPink, .systemOrange, .systemTeal, .systemPurple, .systemMint, .systemRed, .systemBlue, .systemYellow]
            for r in 0..<2 { for c in 0..<4 {
                let x = 240 + CGFloat(c) * 190, y = top - 230 - CGFloat(r) * 260
                rect(x, y, 170, 170, colors[(r * 4 + c) % colors.count].withAlphaComponent(0.8), r: 10)
                rect(x, y - 26, 130, 12, ink)
            } }
        }
    }
}

/// An app's icon by path, or by bundle ID for apps that live elsewhere (Safari's path is a link, which adds an arrow).
@MainActor func icon(_ pathOrID: String) -> NSImage {
    let path = pathOrID.hasPrefix("/") ? pathOrID : NSWorkspace.shared.urlForApplication(withBundleIdentifier: pathOrID)?.path ?? ""
    return NSWorkspace.shared.icon(forFile: path)
}

// MARK: Layout, using Flick's own code

@MainActor func render() {

    let preset = SizePreset.medium
    let metrics = LayoutMetrics()
    let infos = fakes.enumerated().map { i, f in
        WindowInfo(wid: CGWindowID(i + 1), pid: pid_t(i + 1), title: f.title, appName: f.app, bundleID: nil,
                   frame: CGRect(origin: .zero, size: f.size))
    }
    let layout = Layout.layout(aspects: fakes.map { $0.size.width / $0.size.height }, screen: CGSize(width: 1512, height: 900),
                               preset: preset, metrics: metrics)
    let style = TileStyle(preset: preset, metrics: metrics, scale: scale, dark: dark, accent: .systemBlue)

    let panelSize = layout.panelSize
    let margin: CGFloat = 70
    let canvas = CGSize(width: panelSize.width + 2 * margin, height: panelSize.height + 2 * margin)
    let panelRect = CGRect(origin: CGPoint(x: margin, y: margin), size: panelSize)

    let content = QuietLayer()
    content.frame = CGRect(origin: .zero, size: layout.contentSize)
    for (i, info) in infos.enumerated() {
        let f = layout.frames[i]
        let tile = TileLayer()
        tile.configure(info, icon: icon(fakes[i].path), image: windowImage(fakes[i]),
                       frame: CGRect(x: f.minX, y: layout.contentSize.height - f.maxY, width: f.width, height: f.height),
                       layout: layout, style: style)
        tile.setState(selected: i == 1, hovered: i == 1)
        content.addSublayer(tile)
    }

    // MARK: Background and glass

    let W = Int(canvas.width * scale), H = Int(canvas.height * scale)
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.scaleBy(x: scale, y: scale)

    func wallpaper(_ c: CGContext) {
        let colors = dark
            ? [NSColor(red: 0.10, green: 0.12, blue: 0.30, alpha: 1), NSColor(red: 0.32, green: 0.14, blue: 0.40, alpha: 1)]
            : [NSColor(red: 0.42, green: 0.62, blue: 0.98, alpha: 1), NSColor(red: 0.78, green: 0.56, blue: 0.95, alpha: 1)]
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: canvas.width, y: canvas.height), options: [])
        // Soft shapes, so the glass has something to blur.
        for (x, y, r, color) in [(0.18, 0.75, 0.30, NSColor.systemPink), (0.85, 0.25, 0.35, NSColor.systemTeal), (0.55, 0.95, 0.22, NSColor.systemOrange)] {
            c.setFillColor(color.withAlphaComponent(0.55).cgColor)
            let side = canvas.width * r
            c.fillEllipse(in: CGRect(x: canvas.width * x - side / 2, y: canvas.height * y - side / 2, width: side, height: side))
        }
    }
    wallpaper(ctx)
    let background = ctx.makeImage()!

    // The panel: blurred background, a tint and a thin edge, with a shadow (approximates Liquid Glass).
    let glassPath = CGPath(roundedRect: panelRect, cornerWidth: metrics.panelCornerRadius, cornerHeight: metrics.panelCornerRadius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: NSColor(white: 0, alpha: 0.35).cgColor)
    ctx.addPath(glassPath); ctx.setFillColor(NSColor(white: dark ? 0.1 : 1, alpha: 1).cgColor); ctx.fillPath()
    ctx.restoreGState()
    let ci = CIImage(cgImage: background).clampedToExtent().applyingGaussianBlur(sigma: 30 * scale).cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
    let blurred = CIContext().createCGImage(ci, from: CGRect(x: 0, y: 0, width: W, height: H))!
    ctx.saveGState()
    ctx.addPath(glassPath); ctx.clip()
    ctx.draw(blurred, in: CGRect(origin: .zero, size: canvas))
    ctx.setFillColor(NSColor(white: dark ? 0.08 : 1, alpha: dark ? 0.55 : 0.5).cgColor); ctx.fill(panelRect)
    ctx.restoreGState()
    ctx.addPath(glassPath); ctx.setStrokeColor(NSColor(white: 1, alpha: dark ? 0.18 : 0.6).cgColor); ctx.setLineWidth(1); ctx.strokePath()

    // The tiles, placed as SwitcherPanel places them.
    ctx.saveGState()
    ctx.translateBy(x: panelRect.minX + ((panelSize.width - layout.contentSize.width) / 2).rounded(), y: panelRect.minY + metrics.panelPadding)
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { content.render(in: ctx) }
    ctx.restoreGState()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    rep.size = canvas
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    print("wrote \(out) (\(W)×\(H))")
}

MainActor.assumeIsolated { render() }
