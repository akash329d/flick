import AppKit
import SwitcherCore

/// A layer with no implicit animations: nothing in the switcher fades or slides.
class QuietLayer: CALayer {
    override func action(forKey event: String) -> (any CAAction)? { nil }
    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }
}

struct TileStyle {
    var preset: SizePreset
    var metrics: LayoutMetrics
    var scale: CGFloat
    var dark: Bool
    var accent: NSColor
}

/// Renders text and icons into bitmaps ourselves: CATextLayer dropped long titles.
@MainActor
enum Renderer {
    static func image(size: CGSize, scale: CGFloat, dark: Bool, _ draw: (CGRect) -> Void) -> CGImage? {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            draw(CGRect(origin: .zero, size: size))
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    static func header(icon: NSImage, title: String, size: CGSize, style: TileStyle) -> CGImage? {
        image(size: size, scale: style.scale, dark: style.dark) { r in
            let iconSize = style.preset.iconSize
            icon.draw(in: CGRect(x: 0, y: ((r.height - iconSize) / 2).rounded(), width: iconSize, height: iconSize))
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let font = NSFont.systemFont(ofSize: style.preset.titleSize, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
            let x = iconSize + 6
            let lineH = ceil(font.ascender - font.descender)
            let textRect = CGRect(x: x, y: ((r.height - lineH) / 2).rounded(), width: max(0, r.width - x), height: lineH)
            (title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
    }

    static func badge(_ text: String, scale: CGFloat) -> (CGImage?, CGSize) {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let ts = (text as NSString).size(withAttributes: attrs)
        let size = CGSize(width: ceil(ts.width) + 12, height: 18)
        let img = image(size: size, scale: scale, dark: true) { r in
            NSColor(white: 0, alpha: 0.72).setFill()
            NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
            (text as NSString).draw(at: CGPoint(x: 6, y: (r.height - ts.height) / 2), withAttributes: attrs)
        }
        return (img, size)
    }

    /// Grey, or red while the pointer is on it (as in Windows 11): calm until a click would close or quit.
    static func button(_ kind: TileButton, scale: CGFloat, dark: Bool, hot: Bool) -> CGImage? {
        image(size: CGSize(width: 20, height: 20), scale: scale, dark: dark) { r in
            (hot ? NSColor.systemRed : NSColor(white: dark ? 0.35 : 0.85, alpha: 0.95)).setFill()
            NSBezierPath(ovalIn: r).fill()
            let p = NSBezierPath()
            p.lineWidth = 1.6
            p.lineCapStyle = .round
            switch kind {
            case .close:
                p.move(to: CGPoint(x: 6.5, y: 6.5)); p.line(to: CGPoint(x: 13.5, y: 13.5))
                p.move(to: CGPoint(x: 13.5, y: 6.5)); p.line(to: CGPoint(x: 6.5, y: 13.5))
            case .quit:  // A power symbol.
                p.appendArc(withCenter: CGPoint(x: 10, y: 9.5), radius: 4.5, startAngle: 125, endAngle: 55)
                p.move(to: CGPoint(x: 10, y: 10)); p.line(to: CGPoint(x: 10, y: 15))
            }
            (hot ? NSColor.white : NSColor.labelColor).setStroke()
            p.stroke()
        }
    }
}

enum TileButton { case close, quit }

/// One tile: icon and title above a preview. Reused across sessions. Used on the main thread only.
final class TileLayer: QuietLayer {
    let highlight = QuietLayer()
    let header = QuietLayer()
    let shadowHost = QuietLayer()
    let preview = QuietLayer()
    let badge = QuietLayer()
    let closeButton = QuietLayer()
    let quitButton = QuietLayer()
    /// Fades the end of the title under the quit button, which shows only on hover.
    private let headerFade = CAGradientLayer()
    private var headerKey = ""
    private var badgeKey = ""
    private var buttonKey = ""
    private var buttonImages: [TileButton: (normal: CGImage?, hot: CGImage?)] = [:]
    private var hot: TileButton?
    private var previewArea = CGRect.zero  // y-up, tile coordinates

    override init() {
        super.init()
        for l in [highlight, header, shadowHost, badge, closeButton, quitButton] { addSublayer(l) }
        shadowHost.addSublayer(preview)
        highlight.isHidden = true
        closeButton.isHidden = true
        quitButton.isHidden = true
        headerFade.colors = [NSColor.black.cgColor, NSColor.clear.cgColor]
        headerFade.startPoint = CGPoint(x: 0, y: 0.5)
        headerFade.endPoint = CGPoint(x: 1, y: 0.5)
        preview.masksToBounds = true
        preview.contentsGravity = .resize
        shadowHost.shadowColor = NSColor.black.cgColor
        shadowHost.shadowOpacity = 0.28
        shadowHost.shadowRadius = 6
        shadowHost.shadowOffset = CGSize(width: 0, height: -2)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// Lays out the tile at `frame` (y-up, parent coordinates).
    @MainActor func configure(_ info: WindowInfo, icon: NSImage, image: CGImage?, frame: CGRect, layout: TileLayout, style: TileStyle) {
        let m = style.metrics
        self.frame = frame
        contentsScale = style.scale
        for l in [highlight, header, shadowHost, preview, badge, closeButton, quitButton] { l.contentsScale = style.scale }

        highlight.frame = bounds
        highlight.cornerRadius = m.tileCornerRadius
        highlight.borderWidth = 3
        highlight.borderColor = style.accent.cgColor
        highlight.backgroundColor = style.accent.withAlphaComponent(0.2).cgColor

        let headerFrame = CGRect(x: m.tileInset, y: frame.height - m.tileInset - layout.headerHeight,
                                 width: frame.width - 2 * m.tileInset - 22, height: layout.headerHeight)
        let key = "\(info.title)|\(info.appName)|\(headerFrame.size)|\(style.dark)|\(style.preset)|\(style.scale)"
        if key != headerKey {
            headerKey = key
            header.contents = Renderer.header(icon: icon, title: info.title.isEmpty ? info.appName : info.title,
                                              size: headerFrame.size, style: style)
        }
        header.frame = headerFrame

        closeButton.frame = CGRect(x: frame.width - m.tileInset - 20 + 4, y: frame.height - m.tileInset - 20 + 3, width: 20, height: 20)
        quitButton.frame = closeButton.frame.offsetBy(dx: -24, dy: 0)
        headerFade.frame = header.bounds
        let w = max(1, headerFrame.width)
        headerFade.locations = [max(0, (w - 36) / w), max(0, (w - 22) / w)] as [NSNumber]
        let bk = "\(style.dark)|\(style.scale)"
        if bk != buttonKey {
            buttonKey = bk
            for kind in [TileButton.close, .quit] {
                buttonImages[kind] = (Renderer.button(kind, scale: style.scale, dark: style.dark, hot: false),
                                      Renderer.button(kind, scale: style.scale, dark: style.dark, hot: true))
            }
            paintButtons()
        }

        previewArea = CGRect(x: m.tileInset, y: m.tileInset, width: frame.width - 2 * m.tileInset, height: layout.previewHeight)
        preview.cornerRadius = m.previewCornerRadius
        setPreview(image, icon: icon, info: info, style: style)
    }

    @MainActor func setPreview(_ image: CGImage?, icon: NSImage, info: WindowInfo, style: TileStyle) {
        let showIcon = image == nil || info.sharingDisabled
        if showIcon {
            let side = min(previewArea.width, previewArea.height, 96)
            let r = CGRect(x: previewArea.midX - side / 2, y: previewArea.midY - side / 2, width: side, height: side)
            shadowHost.frame = r
            preview.frame = shadowHost.bounds
            preview.contents = icon.layerContents(forContentsScale: style.scale)
            preview.contentsGravity = .resizeAspect
            preview.cornerRadius = 0
            shadowHost.shadowOpacity = 0
        } else if let image {
            let fit = Layout.aspectFit(CGSize(width: image.width, height: image.height), in: previewArea)
            shadowHost.frame = fit
            preview.frame = shadowHost.bounds
            preview.contents = image
            preview.contentsGravity = .resize
            preview.cornerRadius = style.metrics.previewCornerRadius
            shadowHost.shadowOpacity = 0.28
            shadowHost.shadowPath = CGPath(roundedRect: shadowHost.bounds, cornerWidth: style.metrics.previewCornerRadius,
                                           cornerHeight: style.metrics.previewCornerRadius, transform: nil)
        }
        let text: String? = info.isMinimized ? "Minimized" : info.appHidden ? "Hidden"
            : info.isFullscreen ? "Full Screen" : info.onOtherSpace ? "Other Desktop" : nil
        let bk = (style.dark ? "D" : "L") + (text ?? "")
        if bk != badgeKey {
            badgeKey = bk
            if let text {
                let (img, size) = Renderer.badge(text, scale: style.scale)
                badge.contents = img
                badge.bounds = CGRect(origin: .zero, size: size)
            }
        }
        badge.isHidden = text == nil
        if text != nil {
            let host = shadowHost.frame
            badge.frame.origin = CGPoint(x: host.minX + 6, y: host.minY + 6)
        }
    }

    func setState(selected: Bool, hovered: Bool, hotButton: TileButton? = nil) {
        highlight.isHidden = !(selected || hovered)
        highlight.opacity = selected ? 1 : 0.45
        closeButton.isHidden = !hovered
        quitButton.isHidden = !hovered
        header.mask = hovered ? headerFade : nil
        let h = hovered ? hotButton : nil
        if h != hot {
            hot = h
            paintButtons()
        }
    }

    private func paintButtons() {
        closeButton.contents = hot == .close ? buttonImages[.close]?.hot : buttonImages[.close]?.normal
        quitButton.contents = hot == .quit ? buttonImages[.quit]?.hot : buttonImages[.quit]?.normal
    }

    /// Hit-tests a point in tile coordinates (y-up).
    func button(at p: CGPoint) -> TileButton? {
        guard !closeButton.isHidden else { return nil }
        if closeButton.frame.insetBy(dx: -4, dy: -4).contains(p) { return .close }
        if quitButton.frame.insetBy(dx: -2, dy: -4).contains(p) { return .quit }
        return nil
    }
}
