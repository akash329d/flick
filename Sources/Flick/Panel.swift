import AppKit
import SwitcherCore

@MainActor
private func makePanel(level: NSWindow.Level) -> NSPanel {
    let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = level
    // Shows on every desktop, over full-screen apps, and never in Mission Control or the window cycle.
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hidesOnDeactivate = false
    p.isFloatingPanel = true
    p.becomesKeyOnlyIfNeeded = true
    p.animationBehavior = .none
    p.isReleasedWhenClosed = false
    p.alphaValue = 0
    return p
}

/// The one reusable switcher panel: Liquid Glass with CALayer tiles.
@MainActor
final class SwitcherPanel {
    let window: NSPanel
    private let glass = NSGlassEffectView()
    private let host = NSView()
    private let clip = QuietLayer()
    private let content = QuietLayer()
    private let searchBar = QuietLayer()
    private var pool: [TileLayer] = []
    private(set) var tiles: [TileLayer] = []
    private(set) var layout = TileLayout.empty
    private(set) var scrollOffset: CGFloat = 0
    private(set) var revealed = false
    private var orderOutTimer: Timer?
    private var metrics = LayoutMetrics()
    private var searchHeight: CGFloat = 0
    private var style: TileStyle?

    init() {
        window = makePanel(level: .popUpMenu)
        window.ignoresMouseEvents = true  // All mouse input comes through our event tap.
        window.hasShadow = true
        glass.cornerRadius = LayoutMetrics().panelCornerRadius
        glass.style = .regular
        host.wantsLayer = true
        host.layerContentsRedrawPolicy = .never
        glass.contentView = host
        window.contentView = glass
        let root = host.layer!
        root.addSublayer(clip)
        root.addSublayer(searchBar)
        clip.masksToBounds = true
        clip.addSublayer(content)
        searchBar.isHidden = true
    }

    var isOrderedIn: Bool { window.isVisible }

    var isDark: Bool { window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    func applyTheme(_ theme: Theme) {
        switch theme {
        case .system: window.appearance = nil
        case .light: window.appearance = NSAppearance(named: .aqua)
        case .dark: window.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// Lays out tiles. Call inside a CATransaction; the caller flushes.
    func show(layout: TileLayout, items: [WindowInfo], icon: (WindowInfo) -> NSImage, image: (CGWindowID) -> CGImage?,
              selection: Int, hover: Int?, screen: NSScreen, style: TileStyle, query: String?) {
        self.layout = layout
        self.style = style
        metrics = style.metrics
        searchHeight = query == nil ? 0 : 34
        let size = CGSize(width: max(layout.panelSize.width, query == nil ? 0 : 320),
                          height: layout.panelSize.height + searchHeight)
        let vf = screen.visibleFrame
        let origin = CGPoint(x: (vf.midX - size.width / 2).rounded(), y: (vf.midY - size.height / 2).rounded())
        let frame = CGRect(origin: origin, size: size)
        if window.frame != frame { window.setFrame(frame, display: false, animate: false) }
        glass.frame = CGRect(origin: .zero, size: size)
        host.frame = glass.bounds

        let p = metrics.panelPadding
        let clipH = layout.panelSize.height - 2 * p
        clip.frame = CGRect(x: ((size.width - layout.contentSize.width) / 2).rounded(), y: p,
                            width: layout.contentSize.width, height: clipH)
        scrollOffset = Layout.clampScroll(scrollOffset, in: layout, metrics: metrics)

        while pool.count < items.count { pool.append(TileLayer()) }
        for (i, tile) in pool.enumerated() {
            if i < items.count {
                if tile.superlayer == nil { content.addSublayer(tile) }
                let f = layout.frames[i]
                let upFrame = CGRect(x: f.minX, y: layout.contentSize.height - f.maxY, width: f.width, height: f.height)
                tile.configure(items[i], icon: icon(items[i]), image: image(items[i].wid), frame: upFrame, layout: layout, style: style)
                tile.setState(selected: i == selection, hovered: i == hover)
            } else if tile.superlayer != nil {
                tile.removeFromSuperlayer()
            }
        }
        tiles = Array(pool.prefix(items.count))
        scroll(toShow: selection)
        updateSearchBar(query, width: size.width, style: style)
    }

    private func updateSearchBar(_ query: String?, width: CGFloat, style: TileStyle) {
        guard let query else { searchBar.isHidden = true; return }
        searchBar.isHidden = false
        let p = metrics.panelPadding
        let frame = CGRect(x: p + 4, y: layout.panelSize.height - 4, width: width - 2 * p - 8, height: searchHeight - 4)
        searchBar.frame = frame
        searchBar.contentsScale = style.scale
        let text = query.isEmpty ? "Search" : query
        searchBar.contents = Renderer.image(size: frame.size, scale: style.scale, dark: style.dark) { r in
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
            let icon = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!
            icon.draw(in: CGRect(x: 10, y: (r.height - 14) / 2, width: 14, height: 14))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                .foregroundColor: query.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor]
            let s = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: CGPoint(x: 32, y: (r.height - s.height) / 2), withAttributes: attrs)
        }
    }

    func setStates(selection: Int, hover: Int?, closeHovered: Bool = false) {
        for (i, t) in tiles.enumerated() { t.setState(selected: i == selection, hovered: i == hover, closeHovered: closeHovered) }
    }

    func updateTile(_ i: Int, info: WindowInfo, icon: NSImage, image: CGImage?) {
        guard tiles.indices.contains(i), let style else { return }
        tiles[i].setPreview(image, icon: icon, info: info, style: style)
    }

    func scroll(toShow index: Int) {
        setScroll(Layout.scrollOffset(toShow: index, in: layout, current: scrollOffset, metrics: metrics))
    }

    func scroll(by delta: CGFloat) {
        setScroll(Layout.clampScroll(scrollOffset - delta, in: layout, metrics: metrics))
    }

    private func setScroll(_ offset: CGFloat) {
        scrollOffset = layout.scrolls ? offset : 0
        let clipH = clip.bounds.height
        content.frame = CGRect(x: 0, y: clipH - layout.contentSize.height + scrollOffset,
                               width: layout.contentSize.width, height: layout.contentSize.height)
    }

    func resetScroll() { scrollOffset = 0 }

    /// Orders the panel in, still invisible, so revealing it later is just an alpha change.
    func orderIn() {
        orderOutTimer?.invalidate()
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func reveal() { revealed = true; window.alphaValue = 1 }

    /// Hides at once (the caller flushes) and orders out once idle.
    func hide() {
        revealed = false
        window.alphaValue = 0
        orderOutTimer?.invalidate()
        orderOutTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.revealed, self.window.alphaValue == 0 else { return }
                self.window.orderOut(nil)
            }
        }
    }

    /// Screen point (Cocoa, y-up) → tile index and whether it is on the close button.
    func hit(_ screenPoint: CGPoint) -> (index: Int, close: Bool)? {
        let wp = CGPoint(x: screenPoint.x - window.frame.minX, y: screenPoint.y - window.frame.minY)
        guard clip.frame.contains(wp) else { return nil }
        let cp = CGPoint(x: wp.x - clip.frame.minX - content.frame.minX, y: wp.y - clip.frame.minY - content.frame.minY)
        for (i, t) in tiles.enumerated() where t.frame.contains(cp) {
            let tp = CGPoint(x: cp.x - t.frame.minX, y: cp.y - t.frame.minY)
            return (i, t.hitsClose(tp))
        }
        return nil
    }

    func contains(_ screenPoint: CGPoint) -> Bool { window.isVisible && window.frame.contains(screenPoint) }
}

/// The full-size picture of the target window, shown where the window is in the same frame the panel hides,
/// until the real window is on top. It swallows clicks meanwhile.
@MainActor
final class PictureOverlay {
    let window: NSPanel
    private let view = NSView()
    private(set) var wid: CGWindowID?
    private var orderOutTimer: Timer?

    init() {
        window = makePanel(level: .floating)
        window.hasShadow = false
        window.ignoresMouseEvents = true
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .never
        view.layer = QuietLayer()
        view.layer?.contentsGravity = .resize
        window.contentView = view
    }

    var isShowing: Bool { wid != nil }

    /// `cgFrame`: the window's frame in CG coordinates (top-left origin). Caller flushes.
    func show(_ image: CGImage, cgFrame: CGRect, wid: CGWindowID, scale: CGFloat) {
        orderOutTimer?.invalidate()
        self.wid = wid
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = CGRect(x: cgFrame.minX, y: primaryHeight - cgFrame.maxY, width: cgFrame.width, height: cgFrame.height)
        if window.frame != frame { window.setFrame(frame, display: false, animate: false) }
        view.layer?.contentsScale = scale
        view.layer?.contents = image
        window.ignoresMouseEvents = false
        window.alphaValue = 1
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() {
        wid = nil
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        orderOutTimer?.invalidate()
        orderOutTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.wid == nil else { return }
                self.view.layer?.contents = nil
                self.window.orderOut(nil)
            }
        }
    }
}
