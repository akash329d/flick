/// Most-recently-used ordering of windows, independent of how windows are discovered.
///
/// Rules (matching Windows 11 Alt+Tab, with the Mac-specific differences we want):
/// - At launch the on-screen stacking order wins; windows that are not on screen follow.
/// - A focused window moves to the front. A window we switch to moves to the front at once.
/// - A window opened in the background goes last; one opened focused goes first.
public struct WindowOrder<ID: Hashable & Sendable>: Sendable {
    public private(set) var ids: [ID] = []

    public init() {}

    /// Seeds the order: `stacking` is front-to-back on-screen order, `others` the rest in any stable order.
    public mutating func seed(stacking: [ID], others: [ID]) {
        var seen = Set<ID>()
        ids = (stacking + others + ids).filter { seen.insert($0).inserted }
    }

    public func contains(_ id: ID) -> Bool { ids.contains(id) }

    public mutating func add(_ id: ID, focused: Bool) {
        if let i = ids.firstIndex(of: id) {
            if focused { ids.remove(at: i); ids.insert(id, at: 0) }
            return
        }
        if focused { ids.insert(id, at: 0) } else { ids.append(id) }
    }

    /// Moves a window to the front, adding it if unknown.
    public mutating func focus(_ id: ID) { add(id, focused: true) }

    public mutating func remove(_ id: ID) { ids.removeAll { $0 == id } }

    /// Keeps only `alive` ids, preserving order.
    public mutating func retain(_ alive: Set<ID>) { ids.removeAll { !alive.contains($0) } }
}

/// What the switcher needs to know about a window to pick the starting tile.
public struct StartContext: Sendable {
    public var count: Int
    /// The first window in the list is minimized or its app hidden, so it is not actually in front.
    public var firstIsNotInFront: Bool
    public var reverse: Bool

    public init(count: Int, firstIsNotInFront: Bool, reverse: Bool) {
        self.count = count
        self.firstIsNotInFront = firstIsNotInFront
        self.reverse = reverse
    }
}

public enum StartSelection {
    /// Start on the second tile; Shift starts on the last. Minimizing an app's only window leaves the
    /// app frontmost with nothing in front, so start on the first tile then.
    public static func index(_ c: StartContext) -> Int {
        guard c.count > 1 else { return 0 }
        if c.reverse { return c.count - 1 }
        return c.firstIsNotInFront ? 0 : 1
    }
}

/// Keeps the selection stable while tiles come and go.
public enum SelectionAfterChange {
    /// - Parameters:
    ///   - old: ids before the change, `selected` index into it.
    ///   - new: ids after the change.
    /// - Returns: the index into `new` to select.
    /// Closing the selected tile selects the next one, or the previous one if it was last.
    /// Closing any other tile keeps the selection on the same window.
    public static func index<ID: Equatable>(old: [ID], selected: Int, new: [ID]) -> Int {
        guard !new.isEmpty else { return 0 }
        guard old.indices.contains(selected) else { return min(max(selected, 0), new.count - 1) }
        let selectedID = old[selected]
        if let i = new.firstIndex(of: selectedID) { return i }
        // The selected window went away: take the next surviving window after it, else the one before.
        for j in (selected + 1)..<old.count {
            if let i = new.firstIndex(of: old[j]) { return i }
        }
        for j in stride(from: selected - 1, through: 0, by: -1) {
            if let i = new.firstIndex(of: old[j]) { return i }
        }
        return min(selected, new.count - 1)
    }
}
