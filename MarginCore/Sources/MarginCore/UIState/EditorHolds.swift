import Foundation

/// What would be lost if an open notebook's editor were let go (THE-43). Empty = nothing: opening the notebook again
/// reads the same pages, versions and undo steps from disk.
public struct EditorHolds: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Something isn't on disk yet, or is being written (`DocumentSaver.isOnDisk`).
    public static let unsaved = EditorHolds(rawValue: 1 << 0)
    /// An open text box.
    public static let textDraft = EditorHolds(rawValue: 1 << 1)
    /// A recording or a player.
    public static let audio = EditorHolds(rawValue: 1 << 2)
    /// An open sheet, alert or Ask AI panel.
    public static let sheet = EditorHolds(rawValue: 1 << 3)
    /// A message the user hasn't seen yet.
    public static let message = EditorHolds(rawValue: 1 << 4)
    /// Its pages are on screen, in this window or another one.
    public static let onScreen = EditorHolds(rawValue: 1 << 5)
}

extension TabsModel {
    /// The editors this window lets go on a memory warning: those of hidden tabs that hold nothing. The tabs stay.
    /// `editors`: every editor the window keeps, by notebook.
    public func releasable(_ editors: [UUID: EditorHolds], active: UUID?) -> Set<UUID> {
        Set(editors.filter(\.value.isEmpty).keys).subtracting(onScreen(active: active))
    }
}

extension NotebookDocument {
    /// Nothing here is only in memory. `isUnwritten` doesn't know about undo steps that undo.json has no room for.
    var isOnDisk: Bool {
        guard !isDeleted, !isUnwritten, !isSaving else { return false }
        let steps = undoSteps + redoSteps
        return steps.isEmpty || notebook.sync != nil && steps.reduce(0) { $0 + $1.op.estimatedBytes } <= undoFileBudget
    }
}

extension DocumentSaver {
    /// The document can be let go: nothing is unsaved, no save is running or still to be announced, and undo works
    /// after opening the notebook again.
    public var isOnDisk: Bool { !isBusy && document.isOnDisk }
}
