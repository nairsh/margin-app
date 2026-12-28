import Foundation

/// A window's open document tabs and its split view (frames N12/M5): which notebooks are open, in what order, and which two
/// share the window. Pure state: the App opens, saves and drops the editors around these calls.
public struct TabsModel: Equatable, Sendable {
    /// Open notebooks in tab order.
    public private(set) var tabs: [UUID]
    /// The paired split view, if any. Both its documents are always in `tabs`.
    public var split: SplitLayout? { didSet { if split != nil { splitInFocus = nil } } }
    /// The split view Focus Mode put away while it shows one of the two documents alone. Both still count as this window's
    /// (`onScreen`): no other window opens the hidden one, and a recording in it goes on.
    public private(set) var splitInFocus: SplitLayout?

    public init(tabs: [UUID] = [], split: SplitLayout? = nil) {
        self.tabs = tabs
        self.split = split
    }

    /// The saved tabs (uuid strings) that are still live notebooks, in their saved order.
    public init(restoring saved: [String], live: Set<UUID>) {
        self.init(tabs: saved.compactMap(UUID.init(uuidString:)).filter { live.contains($0) })
    }

    /// Shows `id` on its own: ends the split, and puts its tab in place of `replacing`'s when that is open (a library
    /// selection reusing a tab), else at the end. Returns the tab it replaced.
    @discardableResult
    public mutating func open(_ id: UUID, replacing: UUID? = nil) -> UUID? {
        split = nil
        if splitInFocus?.contains(id) == false { splitInFocus = nil }
        if let replacing, replacing != id, let index = tabs.firstIndex(of: replacing) {
            tabs[index] = id
            return replacing
        }
        if !tabs.contains(id) { tabs.append(id) }
        return nil
    }

    /// The tab a library selection reuses when tabs aren't opened anew: the current document, else the last tab
    /// opened from the library if it's still open, else the last tab. nil when `id` is already open.
    public func reusedTab(forOpening id: UUID, current: UUID?, lastLibraryTab: UUID?) -> UUID? {
        guard !tabs.contains(id) else { return nil }
        return current ?? lastLibraryTab.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs.last
    }

    /// The two panes for opening `id` in split view. The requested document goes on the right, where the new pane is
    /// active, unless it is the document already open: then it stays left and the other one opens beside it. The
    /// other is another open tab, else another notebook, both from `live`. nil when there is no second document.
    public func splitPanes(opening id: UUID, current: UUID?, live: [UUID]) -> (left: UUID, right: UUID)? {
        guard let other = (tabs.filter(live.contains) + live).first(where: { $0 != id }) else { return nil }
        let panes: (left: UUID, right: UUID)
        if let current, current != id { panes = (current, id) }
        else if current == id { panes = (id, other) }
        else { panes = (other, id) }
        return panes.left == panes.right ? nil : panes
    }

    /// Shows `layout`, adding a tab for either document that has none.
    public mutating func showSplit(_ layout: SplitLayout) {
        tabs = layout.includingBothPanes(in: tabs)
        split = layout
    }

    /// Focus Mode shows one page: the active document alone.
    public mutating func putSplitAwayForFocus() {
        let current = split
        split = nil
        splitInFocus = current
    }

    /// The split Focus Mode put away, with the document now open active. Setting `split` to it brings it back.
    public func splitAfterFocus(active: UUID?) -> SplitLayout? {
        guard var back = splitInFocus, let side = active.flatMap(back.side(for:)) else { return nil }
        back.activate(side)
        return back
    }

    /// Focus Mode ended without its split coming back.
    public mutating func forgetSplitInFocus() { splitInFocus = nil }

    /// Closes `id`'s tab. Returns the tab that takes its place: the other document of a split that Focus Mode put away,
    /// else the one now at its position, else the new last tab.
    @discardableResult
    public mutating func close(_ id: UUID) -> UUID? {
        let index = tabs.firstIndex(of: id) ?? 0
        tabs.removeAll { $0 == id }
        if let pair = splitInFocus, let side = pair.side(for: id) {
            splitInFocus = nil
            return pair.closing(side)
        }
        return tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)]
    }

    public mutating func move(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(of: id) else { return }
        tabs.remove(at: from)
        tabs.insert(id, at: min(max(0, index), tabs.count))
    }

    /// Drops what refers to notebooks that are gone (trashed or deleted, here or by sync): a split with a pane gone
    /// ends, and their tabs close. Returns whether any tab closed.
    @discardableResult
    public mutating func prune(live: Set<UUID>) -> Bool {
        if let split, !live.contains(split.leftID) || !live.contains(split.rightID) { self.split = nil }
        if let pair = splitInFocus, !live.contains(pair.leftID) || !live.contains(pair.rightID) { splitInFocus = nil }
        let before = tabs.count
        tabs.removeAll { !live.contains($0) }
        return tabs.count != before
    }

    /// The document that takes the window when some notebooks are gone. Ask before `prune`. `active` itself while it is
    /// live; else the split's other pane, which is on screen already (or was before Focus Mode); else what `close` would open: the tab that ends
    /// up in its place, or the new last tab. nil = show the library: no tab left, or `opensNextTab` is false (the user
    /// didn't trash it here, so the pen must not land in a notebook they didn't choose).
    func successor(of active: UUID, live: Set<UUID>, opensNextTab: Bool = true) -> UUID? {
        if live.contains(active) { return active }
        if let split = split ?? splitInFocus, let side = split.side(for: active), live.contains(split.closing(side)) { return split.closing(side) }
        guard opensNextTab else { return nil }
        let left = tabs.filter { live.contains($0) }
        let index = tabs.prefix { $0 != active }.filter { live.contains($0) }.count
        return left.isEmpty ? nil : left[min(index, left.count - 1)]
    }

    /// No tabs, no split (a screenshot state that shows the library).
    public mutating func removeAll() { tabs = []; split = nil; splitInFocus = nil }
}
