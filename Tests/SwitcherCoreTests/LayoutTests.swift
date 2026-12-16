import CoreGraphics
import Testing
@testable import SwitcherCore

@Suite struct LayoutTests {
    let screen = CGSize(width: 1512, height: 945)
    let m = LayoutMetrics()

    @Test func fourRowsFill77PercentOfHeight() {
        let l = Layout.layout(aspects: [1.6], screen: screen, preset: .medium)
        let fourRows = 4 * l.tileHeight + 3 * m.gap
        #expect(abs(fourRows - screen.height * 0.77) < 4)
    }

    @Test func presetsFitFiveFourThreeRows() {
        let h = { (p: SizePreset) in Layout.layout(aspects: [1.6], screen: screen, preset: p).tileHeight }
        #expect(h(.small) < h(.medium))
        #expect(h(.medium) < h(.large))
        #expect(abs((5 * h(.small) + 4 * m.gap) - screen.height * 0.77) < 5)
        #expect(abs((3 * h(.large) + 2 * m.gap) - screen.height * 0.77) < 3)
    }

    @Test func widthsFollowClampedAspect() {
        let l = Layout.layout(aspects: [0.3, 1.0, 5.0], screen: screen, preset: .medium)
        let p = l.previewHeight
        #expect(l.frames[0].width == max(m.minTileWidth, (p * 0.85 + 24).rounded()))
        #expect(l.frames[1].width == max(m.minTileWidth, (p * 1.0 + 24).rounded()))
        #expect(l.frames[2].width == (p * 1.9 + 24).rounded())
        #expect(Set(l.frames.map(\.height)).count == 1)
    }

    @Test func minimumTileWidth() {
        let l = Layout.layout(aspects: [0.1], screen: CGSize(width: 800, height: 300), preset: .large)
        #expect(l.frames[0].width >= 120)
    }

    @Test func panelHugsTilesUpTo90Percent() {
        let one = Layout.layout(aspects: [1.6], screen: screen, preset: .medium)
        #expect(one.panelSize.width == one.frames[0].width + 2 * m.panelPadding)
        let many = Layout.layout(aspects: Array(repeating: 1.6, count: 30), screen: screen, preset: .medium)
        #expect(many.panelSize.width <= screen.width * 0.9 + 0.5)
    }

    @Test func rowsAreEvenNotFilledFirst() {
        #expect(Layout.evenRowCounts(n: 10, rows: 2) == [5, 5])
        #expect(Layout.evenRowCounts(n: 10, rows: 3) == [4, 3, 3])
        // Ten windows that need two rows split 5 + 5 rather than e.g. 6 + 4.
        let l = Layout.layout(aspects: Array(repeating: 1.6, count: 10), screen: screen, preset: .medium)
        if l.rows.count == 2 { #expect(l.rows.map(\.count) == [5, 5]) }
        let counts = l.rows.map(\.count)
        #expect((counts.max() ?? 0) - (counts.min() ?? 0) <= 1)
    }

    @Test func rowsAreCentered() {
        let l = Layout.layout(aspects: Array(repeating: 1.6, count: 7), screen: screen, preset: .medium)
        for row in l.rows {
            let left = l.frames[row.first!].minX
            let right = l.contentSize.width - l.frames[row.last!].maxX
            #expect(abs(left - right) <= 1)
        }
    }

    @Test func overflowShrinksToFiveRowsThenScrolls() {
        let medium = Layout.layout(aspects: [1.6], screen: screen, preset: .medium)
        let l = Layout.layout(aspects: Array(repeating: 1.6, count: 200), screen: screen, preset: .medium)
        #expect(l.tileHeight < medium.tileHeight)
        #expect(abs((5 * l.tileHeight + 4 * m.gap) - screen.height * 0.77) < 5)
        #expect(l.visibleRows == 5)
        #expect(l.scrolls)
        let somewhat = Layout.layout(aspects: Array(repeating: 1.6, count: 30), screen: screen, preset: .medium)
        #expect(!somewhat.scrolls || somewhat.visibleRows == 5)
    }

    @Test func scrollKeepsSelectionVisible() {
        let l = Layout.layout(aspects: Array(repeating: 1.6, count: 200), screen: screen, preset: .medium)
        let last = l.frames.count - 1
        let off = Layout.scrollOffset(toShow: last, in: l, current: 0)
        let viewport = l.panelSize.height - 2 * m.panelPadding
        #expect(l.frames[last].maxY <= off + viewport + 0.5)
        #expect(Layout.scrollOffset(toShow: 0, in: l, current: off) == 0)
    }

    @Test func navigationWrapsInListOrder() {
        let l = Layout.layout(aspects: Array(repeating: 1.6, count: 10), screen: screen, preset: .medium)
        #expect(Navigation.move(from: 9, .next, layout: l) == 0)
        #expect(Navigation.move(from: 0, .previous, layout: l) == 9)
        #expect(Navigation.move(from: 0, .left, layout: l) == 9)
        let endOfFirstRow = l.rows[0].last!
        #expect(Navigation.move(from: endOfFirstRow, .right, layout: l) == endOfFirstRow + 1)
    }

    @Test func upDownPickHorizontallyNearestAndWrap() {
        // Rows of 4 and 3: the 3-row is centered, so tile 4 sits between tiles 0 and 1.
        let aspects: [CGFloat] = Array(repeating: 1.6, count: 7)
        let small = CGSize(width: 1000, height: 945)
        let l = Layout.layout(aspects: aspects, screen: small, preset: .medium)
        guard l.rows.count >= 2 else { Issue.record("expected 2+ rows, got \(l.rows)"); return }
        for i in l.rows[0] {
            let j = Navigation.move(from: i, .down, layout: l)
            #expect(l.rows[1].contains(j))
            let nearest = l.rows[1].min { abs(l.frames[$0].midX - l.frames[i].midX) < abs(l.frames[$1].midX - l.frames[i].midX) }
            #expect(j == nearest)
        }
        let lastRow = l.rows.count - 1
        #expect(l.rows[lastRow].contains(Navigation.move(from: l.rows[0][0], .up, layout: l)))
        #expect(l.rows[0].contains(Navigation.move(from: l.rows[lastRow][0], .down, layout: l)))
    }

    @Test func aspectFitCenters() {
        let r = Layout.aspectFit(CGSize(width: 200, height: 100), in: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(r == CGRect(x: 0, y: 25, width: 100, height: 50))
    }
}
