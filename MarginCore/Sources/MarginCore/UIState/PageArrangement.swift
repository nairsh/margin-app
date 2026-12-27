import Foundation

/// Page-order planning for the page navigator (Figma N4a strip, N4b all pages, T5 Manage pages, B11 reorder
/// without dragging). Pure functions over page ids; `NotebookDocument` turns the plan into one undo step.
///
/// An *insertion gap* is an index into the current order, `0...order.count`: "land before the page that is at this
/// index now" (`order.count` = at the end). Drag and drop, "Move Before/After" and "Move to Page…" all reduce to it.
public enum PageArrangement {
    /// Single-page moves, in `Notebook.movePage(from:to:)` terms (remove at `from`, then insert at `to` in the
    /// shortened list), that land the block. Only moving pages are moved and a page already in place is skipped, so
    /// sync stamps no more pages than needed.
    public static func moves(_ order: [UUID], moving: Set<UUID>, gap: Int) -> [(from: Int, to: Int)] {
        let gap = min(max(gap, 0), order.count)
        let block = order.filter { moving.contains($0) }
        guard !block.isEmpty else { return [] }
        // The block lands right before the first page at or after the gap that isn't moving (nil = the end).
        // Placed last page first, each right before the one placed after it: pages already in place stay put.
        var next = order[gap...].first { !moving.contains($0) }
        var work = order, out: [(from: Int, to: Int)] = []
        for id in block.reversed() {
            let from = work.firstIndex(of: id)!
            work.remove(at: from)
            let to = next.map { work.firstIndex(of: $0)! } ?? work.count
            work.insert(id, at: to)
            if from != to { out.append((from, to)) }
            next = id
        }
        return out
    }

    /// B11 "Move to Page…": the gap that leaves `id` at 1-based `position` (clamped to the notebook). nil when
    /// `id` isn't in `order` or is already there.
    public static func gap(moving id: UUID, toPosition position: Int, in order: [UUID]) -> Int? {
        guard let from = order.firstIndex(of: id) else { return nil }
        let target = min(max(position, 1), order.count) - 1
        guard target != from else { return nil }
        // Gaps count the page itself: moving later means landing after the page now at `target`.
        return target > from ? target + 1 : target
    }

    /// B11 "Move Before Page n" / "Move After Page n" for one page: one place towards the start or the end.
    /// nil at the edge. Returns the gap and the 1-based number of the neighbour it passes (for the menu title).
    public static func neighbourMove(_ id: UUID, later: Bool, in order: [UUID]) -> (gap: Int, passes: Int)? {
        guard let i = order.firstIndex(of: id) else { return nil }
        if later { return i + 1 < order.count ? (i + 2, i + 2) : nil }
        return i > 0 ? (i - 1, i) : nil
    }

    /// Shift-click / shift-tap range selection: the ids from `anchor` to `id`, both included, in page order.
    /// Just `id` when the anchor is gone.
    public static func range(from anchor: UUID?, to id: UUID, in order: [UUID]) -> [UUID] {
        guard let b = order.firstIndex(of: id) else { return [] }
        guard let anchor, let a = order.firstIndex(of: anchor) else { return [id] }
        return Array(order[min(a, b)...max(a, b)])
    }

    /// The ids of `selection` in page order (actions run and report in reading order).
    public static func inOrder(_ selection: Set<UUID>, _ order: [UUID]) -> [UUID] {
        order.filter { selection.contains($0) }
    }

    /// The drop gap for a drop onto the page at `index`: its leading half lands before it, its trailing half after.
    public static func dropGap(onto index: Int, trailingHalf: Bool) -> Int { trailingHalf ? index + 1 : index }

    /// "Delete" is allowed while at least one page would stay (a notebook always has a page).
    public static func canDelete(_ selection: Set<UUID>, from order: [UUID]) -> Bool {
        let hit = order.filter { selection.contains($0) }.count
        return hit > 0 && hit < order.count
    }

    /// T5 "Bookmark" on a selection: bookmarks all unless every selected page already has one, then removes them.
    public static func bookmarkTurnsOn(_ selected: [PageInfo]) -> Bool {
        selected.contains { $0.bookmark == nil }
    }
}
