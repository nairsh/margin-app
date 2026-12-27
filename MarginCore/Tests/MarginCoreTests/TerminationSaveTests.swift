import Foundation
import Testing
@testable import MarginCore

/// The last save before the app ends (THE-11). It is synchronous: nothing here awaits it.
@MainActor struct TerminationSaveTests {
    private struct Refused: Error, Equatable { let what: String }

    private func draw(_ document: NotebookDocument) throws -> UUID {
        let stroke = inkStroke()
        try document.apply(.add([stroke]), to: document.notebook.pages[0].id)
        return stroke.id
    }
    /// What the next launch reads.
    private func idsOnDisk(_ id: UUID, _ root: URL) throws -> [UUID] {
        let document = try freshStore(root).openNotebook(id)
        return try document.content(for: document.notebook.pages[0].id).elements.map(\.id)
    }

    @Test func openTextAndInkAreOnDiskBeforeARecordingIsStopped() throws {
        let store = try freshStore(), root = store.rootURL
        let document = try store.newNotebook("A").doc, id = document.notebook.id
        let ink = try draw(document)
        let text = TextElement(frame: CGRect(x: 0, y: 0, width: 100, height: 30), text: "Still open", fontSize: 17, color: .black)
        var seen: [UUID] = []
        try store.saveBeforeTermination(
            drafts: [{ _ = try document.commitTextDraft(text, on: document.notebook.pages[0].id, original: nil) }],
            // Finishing a long recording can use up the time the system gives: the ink must not wait for it.
            recordings: [{ seen = try idsOnDisk(id, root) }])
        #expect(seen == [ink, text.id])
        #expect(!document.hasUnsavedChanges)
    }

    @Test func oneFailureLosesOnlyItselfAndIsReported() throws {
        let store = try freshStore(), root = store.rootURL
        let documents = try (0..<2).map { try store.newNotebook("\($0)").doc }
        let ink = try documents.map(draw)
        var recordingStopped = false
        #expect(throws: Refused(what: "text")) {
            try store.saveBeforeTermination(drafts: [{ throw Refused(what: "text") }],
                                            recordings: [{ throw Refused(what: "audio") }, { recordingStopped = true }])
        }
        #expect(try documents.map { try idsOnDisk($0.notebook.id, root) } == ink.map { [$0] })
        #expect(recordingStopped)
    }

    /// The main thread can't wait for an async save here (the save needs the main thread to finish), so the last save
    /// must stand on its own while one is running.
    @Test func itDoesNotWaitForOrLoseToASaveThatIsRunning() async throws {
        let store = try freshStore(), root = store.rootURL
        let document = try store.newNotebook("A").doc, id = document.notebook.id
        for _ in 0..<20 {
            _ = try draw(document)
            let running = Task { try await document.saveInBackground() }
            await Task.yield()   // it has taken its snapshot
            _ = try draw(document)
            try store.saveBeforeTermination(drafts: [], recordings: [])
            let now = try document.content(for: document.notebook.pages[0].id).elements.map(\.id)
            #expect(try idsOnDisk(id, root) == now)
            try await running.value
            #expect(try idsOnDisk(id, root) == now, "the older save must not write over it")
        }
    }
}
