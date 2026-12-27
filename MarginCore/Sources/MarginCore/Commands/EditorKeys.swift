/// Which of the editor's plain editing keys (Delete, ⌘C, ⌘X, ⌘V, Esc) act on the ink. While a text field has the
/// keyboard, or a sheet covers the page, they belong to the field or the sheet: Backspace in the find bar must never
/// delete a lasso selection (THE-64).
public struct EditorKeys: Equatable, Sendable {
    public var hasSelection: Bool
    /// A text field anywhere in the window has the keyboard: find, Ask AI, a rename, a sheet's field, a text box.
    public var isTyping: Bool
    public var sheetIsOpen: Bool

    public init(hasSelection: Bool, isTyping: Bool, sheetIsOpen: Bool) {
        self.hasSelection = hasSelection
        self.isTyping = isTyping
        self.sheetIsOpen = sheetIsOpen
    }

    /// The keys belong to the page (Paste needs no selection).
    public var reachPage: Bool { !isTyping && !sheetIsOpen }
    /// Delete, Cut, Copy and Esc act on the lasso selection.
    public var reachSelection: Bool { hasSelection && reachPage }
}
