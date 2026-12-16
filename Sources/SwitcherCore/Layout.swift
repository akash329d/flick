import CoreGraphics

public enum SizePreset: String, CaseIterable, Sendable {
    case small, medium, large

    /// How many rows of tiles fill 77% of the screen's height.
    public var rowsToFit: Int {
        switch self { case .small: 5; case .medium: 4; case .large: 3 }
    }
    public var iconSize: CGFloat {
        switch self { case .small: 18; case .medium: 26; case .large: 28 }
    }
    public var titleSize: CGFloat {
        switch self { case .small: 13; case .medium: 14; case .large: 16 }
    }
}

public struct LayoutMetrics: Sendable {
    public var panelPadding: CGFloat = 16
    public var panelCornerRadius: CGFloat = 34
    public var tileInset: CGFloat = 12
    public var tileCornerRadius: CGFloat = 18
    public var minTileWidth: CGFloat = 120
    public var previewCornerRadius: CGFloat = 7
    public var gap: CGFloat = 6
    public var headerSpacing: CGFloat = 8
    public var minAspect: CGFloat = 0.85
    public var maxAspect: CGFloat = 1.9
    public var heightFraction: CGFloat = 0.77
    public var maxWidthFraction: CGFloat = 0.9
    /// On overflow, tiles shrink to the size that fits this many rows, then the panel scrolls.
    public var overflowRows: Int = 5

    public init() {}
}

public struct TileLayout: Equatable, Sendable {
    /// Tile frames in content coordinates: origin at the top-left of the scrolling content, y grows down.
    public var frames: [CGRect]
    /// Indices of tiles in each row, in list order.
    public var rows: [[Int]]
    /// Size of all rows, without padding.
    public var contentSize: CGSize
    /// Size of the visible panel, padding included.
    public var panelSize: CGSize
    public var tileHeight: CGFloat
    public var headerHeight: CGFloat
    public var previewHeight: CGFloat
    public var visibleRows: Int
    public var scrolls: Bool

    public static let empty = TileLayout(frames: [], rows: [], contentSize: .zero, panelSize: .zero,
                                         tileHeight: 0, headerHeight: 0, previewHeight: 0, visibleRows: 0, scrolls: false)

    /// The preview area inside a tile, in the tile's own coordinates (y down).
    public func previewArea(tileWidth: CGFloat, metrics: LayoutMetrics) -> CGRect {
        CGRect(x: metrics.tileInset,
               y: metrics.tileInset + headerHeight + metrics.headerSpacing,
               width: tileWidth - 2 * metrics.tileInset,
               height: previewHeight)
    }
}

public enum Layout {
    public static func headerHeight(_ preset: SizePreset) -> CGFloat {
        max(preset.iconSize, (preset.titleSize * 1.3).rounded(.up))
    }

    /// Tile height for `rows` rows filling `heightFraction` of the screen.
    public static func tileHeight(rows: Int, screenHeight: CGFloat, metrics: LayoutMetrics) -> CGFloat {
        let total = screenHeight * metrics.heightFraction - CGFloat(rows - 1) * metrics.gap
        return (total / CGFloat(rows)).rounded(.down)
    }

    public static func clampedAspect(_ aspect: CGFloat, metrics: LayoutMetrics) -> CGFloat {
        guard aspect.isFinite, aspect > 0 else { return 1.6 }
        return min(max(aspect, metrics.minAspect), metrics.maxAspect)
    }

    /// Splits `n` items into `r` rows whose counts differ by at most one, larger rows first (5+5, 4+3+3).
    public static func evenRowCounts(n: Int, rows r: Int) -> [Int] {
        guard n > 0, r > 0 else { return [] }
        let base = n / r, extra = n % r
        return (0..<r).map { $0 < extra ? base + 1 : base }
    }

    public static func layout(aspects: [CGFloat], screen: CGSize, preset: SizePreset,
                              metrics: LayoutMetrics = LayoutMetrics()) -> TileLayout {
        guard !aspects.isEmpty else { return .empty }
        let first = attempt(aspects: aspects, screen: screen, preset: preset, rowsFit: preset.rowsToFit, metrics: metrics)
        if first.rows.count <= preset.rowsToFit { return first }
        let rowsFit = max(preset.rowsToFit, metrics.overflowRows)
        return attempt(aspects: aspects, screen: screen, preset: preset, rowsFit: rowsFit, metrics: metrics)
    }

    private static func attempt(aspects: [CGFloat], screen: CGSize, preset: SizePreset, rowsFit: Int,
                                metrics m: LayoutMetrics) -> TileLayout {
        let tileH = tileHeight(rows: rowsFit, screenHeight: screen.height, metrics: m)
        let headerH = headerHeight(preset)
        let previewH = max(1, tileH - 2 * m.tileInset - headerH - m.headerSpacing)
        let widths = aspects.map { a -> CGFloat in
            max(m.minTileWidth, (previewH * clampedAspect(a, metrics: m) + 2 * m.tileInset).rounded())
        }
        let maxRowWidth = screen.width * m.maxWidthFraction - 2 * m.panelPadding
        let n = widths.count

        func rowWidth(_ range: Range<Int>) -> CGFloat {
            widths[range].reduce(0, +) + CGFloat(max(0, range.count - 1)) * m.gap
        }
        func split(_ r: Int) -> [Range<Int>] {
            var start = 0
            return evenRowCounts(n: n, rows: r).map { c in defer { start += c }; return start..<(start + c) }
        }

        var ranges = split(n)
        for r in 1...n {
            let candidate = split(r)
            if candidate.allSatisfy({ rowWidth($0) <= maxRowWidth }) { ranges = candidate; break }
        }

        let contentWidth = min(maxRowWidth, ranges.map(rowWidth).max() ?? 0)
        var frames = [CGRect](repeating: .zero, count: n)
        for (rowIndex, range) in ranges.enumerated() {
            let w = rowWidth(range)
            var x = ((contentWidth - w) / 2).rounded()
            let y = CGFloat(rowIndex) * (tileH + m.gap)
            for i in range {
                frames[i] = CGRect(x: x, y: y, width: widths[i], height: tileH)
                x += widths[i] + m.gap
            }
        }
        let rowCount = ranges.count
        let visibleRows = min(rowCount, rowsFit)
        let contentHeight = CGFloat(rowCount) * tileH + CGFloat(rowCount - 1) * m.gap
        let visibleHeight = CGFloat(visibleRows) * tileH + CGFloat(visibleRows - 1) * m.gap
        return TileLayout(
            frames: frames,
            rows: ranges.map { Array($0) },
            contentSize: CGSize(width: contentWidth, height: contentHeight),
            panelSize: CGSize(width: contentWidth + 2 * m.panelPadding, height: visibleHeight + 2 * m.panelPadding),
            tileHeight: tileH, headerHeight: headerH, previewHeight: previewH,
            visibleRows: visibleRows, scrolls: rowCount > visibleRows)
    }

    /// The scroll offset (content y at the top of the viewport) that keeps tile `index` fully visible.
    public static func scrollOffset(toShow index: Int, in layout: TileLayout, current: CGFloat,
                                    metrics: LayoutMetrics = LayoutMetrics()) -> CGFloat {
        guard layout.scrolls, layout.frames.indices.contains(index) else { return 0 }
        let viewport = layout.panelSize.height - 2 * metrics.panelPadding
        let f = layout.frames[index]
        var offset = current
        if f.minY < offset { offset = f.minY }
        if f.maxY > offset + viewport { offset = f.maxY - viewport }
        return clampScroll(offset, in: layout, metrics: metrics)
    }

    public static func clampScroll(_ offset: CGFloat, in layout: TileLayout,
                                   metrics: LayoutMetrics = LayoutMetrics()) -> CGFloat {
        let viewport = layout.panelSize.height - 2 * metrics.panelPadding
        return min(max(0, offset), max(0, layout.contentSize.height - viewport))
    }

    /// Aspect-fits an image of `imageSize` into `area`, centered.
    public static func aspectFit(_ imageSize: CGSize, in area: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return area }
        let s = min(area.width / imageSize.width, area.height / imageSize.height)
        let w = (imageSize.width * s).rounded(), h = (imageSize.height * s).rounded()
        return CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h)
    }
}

public enum Direction: Sendable { case next, previous, left, right, up, down }

public enum Navigation {
    /// Tab and Left/Right follow list order across rows; Up/Down go to the horizontally nearest tile
    /// in the adjacent row. All of them wrap.
    public static func move(from index: Int, _ direction: Direction, layout: TileLayout) -> Int {
        let n = layout.frames.count
        guard n > 0 else { return 0 }
        let i = min(max(index, 0), n - 1)
        switch direction {
        case .next, .right: return (i + 1) % n
        case .previous, .left: return (i - 1 + n) % n
        case .up, .down:
            guard let r = layout.rows.firstIndex(where: { $0.contains(i) }) else { return i }
            let count = layout.rows.count
            let target = direction == .down ? (r + 1) % count : (r - 1 + count) % count
            let midX = layout.frames[i].midX
            return layout.rows[target].min { abs(layout.frames[$0].midX - midX) < abs(layout.frames[$1].midX - midX) } ?? i
        }
    }
}
