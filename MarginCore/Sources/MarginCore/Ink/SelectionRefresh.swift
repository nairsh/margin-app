import Foundation

extension NotebookDocument {
    /// A selection as its page holds it now: current values, without the elements that are gone, in the same order.
    /// A selection is a copy, and moving, resizing or recolouring it writes the copy back. After a sync merge or
    /// another edit an old copy would undo that change, so refresh it first. Empty when the page is gone or unreadable.
    public func current(_ selection: [CanvasElement], on pageID: PageInfo.ID) -> [CanvasElement] {
        guard !selection.isEmpty, pageIndex(of: pageID) != nil, let elements = try? content(for: pageID).elements else { return [] }
        let ids = Set(selection.map(\.id))
        let now = Dictionary(elements.filter { ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return selection.compactMap { now[$0.id] }
    }
}
