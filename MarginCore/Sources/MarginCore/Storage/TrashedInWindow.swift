import Foundation

/// What one window does when notebooks open in it are in the trash (THE-25): which close, what takes the window and
/// what is said. Pure: the App asks `LibraryStore.closeTrashedEditor` about each one first, then carries this out.
public struct TrashedInWindow: Equatable, Sendable {
    /// One trashed notebook that is on screen, or that the user put away while it waited.
    public struct Notebook: Sendable {
        public var id: UUID
        public var decision: TrashedEditor
        public var isRecording: Bool

        public init(id: UUID, decision: TrashedEditor, isRecording: Bool = false) {
            self.id = id
            self.decision = decision
            self.isRecording = isRecording
        }
    }

    /// `TabsModel.pane(for:active:)` says where to show it.
    public struct Message: Equatable, Sendable {
        public var about: UUID
        public var text: String
    }

    /// The notebooks that keep their tabs: the live ones, and trashed ones that stay open.
    public let live: Set<UUID>
    /// Open until a stroke or a recording ends.
    public let waiting: Set<UUID>
    public let closing: [UUID]
    /// The document that has the window afterwards, nil = the library.
    public let shown: UUID?
    /// Started waiting for a recording just now.
    private let startsWaiting: [UUID]

    /// `waiting`: those that waited before this.
    public init(_ trashed: [Notebook], waiting before: Set<UUID>, live: Set<UUID>, tabs: TabsModel, active: UUID?) {
        var opensNextTab = true, closing: [UUID] = []
        for notebook in trashed {
            guard case .close(let trashedHere) = notebook.decision else { continue }
            closing.append(notebook.id)
            if !trashedHere { opensNextTab = false }
        }
        let kept = live.union(trashed.map(\.id)).subtracting(closing)
        let waits = trashed.filter { $0.decision == .wait }
        self.live = kept
        self.closing = closing
        waiting = Set(waits.map(\.id))
        startsWaiting = waits.filter { $0.isRecording && !before.contains($0.id) }.map(\.id)
        shown = active.flatMap { tabs.successor(of: $0, live: kept, opensNextTab: opensNextTab) }
    }

    /// Ask when the recordings of `closing` were stopped. `recorded`: `LibraryStore.recordedInTrash`. However many
    /// close at once, one message says so, about one with a recording if there is any.
    public func messages(title: (UUID) -> String, recorded: (UUID) -> Bool) -> [Message] {
        var all = startsWaiting.map { Message(about: $0, text: TrashRetention.waitingNotice(title: title($0))) }
        let withRecording = closing.first(where: recorded)
        if let id = withRecording ?? closing.first {
            all.append(Message(about: id, text: TrashRetention.closedNotice(title: title(id), withRecording: withRecording != nil)))
        }
        return all
    }
}

extension TabsModel {
    /// The pane that shows a message about `id`: its own while it is on screen, else the active document's.
    /// nil = no document is open, so the library shows it.
    public func pane(for id: UUID, active: UUID?) -> UUID? {
        onScreen(active: active).contains(id) ? id : active
    }
}
