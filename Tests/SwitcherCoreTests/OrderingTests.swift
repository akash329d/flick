import Testing
@testable import SwitcherCore

@Suite struct OrderingTests {
    @Test func launchUsesStackingOrderThenOthers() {
        var o = WindowOrder<Int>()
        o.seed(stacking: [3, 1, 2], others: [9, 1])
        #expect(o.ids == [3, 1, 2, 9])
    }

    @Test func focusMovesToFront() {
        var o = WindowOrder<Int>()
        o.seed(stacking: [1, 2, 3], others: [])
        o.focus(3)
        #expect(o.ids == [3, 1, 2])
    }

    @Test func backgroundWindowGoesLastFocusedGoesFirst() {
        var o = WindowOrder<Int>()
        o.seed(stacking: [1, 2], others: [])
        o.add(7, focused: false)
        o.add(8, focused: true)
        #expect(o.ids == [8, 1, 2, 7])
        o.add(7, focused: false)  // Re-adding a known window in the background does not move it.
        #expect(o.ids == [8, 1, 2, 7])
    }

    @Test func removeAndRetain() {
        var o = WindowOrder<Int>()
        o.seed(stacking: [1, 2, 3, 4], others: [])
        o.remove(2)
        o.retain([1, 4])
        #expect(o.ids == [1, 4])
    }

    @Test func startsOnSecondTile() {
        #expect(StartSelection.index(.init(count: 5, firstIsNotInFront: false, reverse: false)) == 1)
    }

    @Test func shiftTabFirstOpensOnLastTile() {
        #expect(StartSelection.index(.init(count: 5, firstIsNotInFront: false, reverse: true)) == 4)
    }

    @Test func oneWindowShowsOneSelectedTile() {
        #expect(StartSelection.index(.init(count: 1, firstIsNotInFront: false, reverse: false)) == 0)
        #expect(StartSelection.index(.init(count: 1, firstIsNotInFront: false, reverse: true)) == 0)
    }

    @Test func minimizedOnlyWindowStartsOnFirstTile() {
        // Minimizing an app's only window leaves it first in the list but not in front; the next switch restores it.
        #expect(StartSelection.index(.init(count: 4, firstIsNotInFront: true, reverse: false)) == 0)
    }

    @Test func minimizeThenSwitchRestoresIt() {
        // Minimizing a window of an app with another window: the other window gains focus and moves first,
        // leaving the minimized one second, where the switcher starts.
        var o = WindowOrder<Int>()
        o.seed(stacking: [1, 2, 3], others: [])
        o.focus(2)
        let start = StartSelection.index(.init(count: o.ids.count, firstIsNotInFront: false, reverse: false))
        #expect(o.ids[start] == 1)
    }

    @Test func closingSelectedSelectsNext() {
        #expect(SelectionAfterChange.index(old: [1, 2, 3, 4], selected: 1, new: [1, 3, 4]) == 1)  // -> 3
    }

    @Test func closingSelectedLastSelectsPrevious() {
        #expect(SelectionAfterChange.index(old: [1, 2, 3, 4], selected: 3, new: [1, 2, 3]) == 2)
    }

    @Test func closingAnotherKeepsSelection() {
        #expect(SelectionAfterChange.index(old: [1, 2, 3, 4], selected: 2, new: [2, 3, 4]) == 1)  // still 3
        #expect(SelectionAfterChange.index(old: [1, 2, 3, 4], selected: 2, new: [1, 2, 3, 4, 5]) == 2)
    }

    @Test func newBackgroundWindowWhilePanelUpKeepsSelection() {
        var o = WindowOrder<Int>()
        o.seed(stacking: [1, 2, 3], others: [])
        let old = o.ids
        o.add(9, focused: false)
        #expect(o.ids.last == 9)
        #expect(SelectionAfterChange.index(old: old, selected: 1, new: o.ids) == 1)
    }

    @Test func searchMatchesTitleAndApp() {
        let items = [(title: "Inbox", app: "Mail"), (title: "README.md", app: "Code"), (title: "Notes", app: "Safari")]
        #expect(Search.filter(items, query: "mail") == [0])
        #expect(Search.filter(items, query: "re co") == [1])
        #expect(Search.filter(items, query: "") == [0, 1, 2])
    }
}
