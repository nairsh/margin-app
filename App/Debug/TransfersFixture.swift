#if DEBUG
import Foundation
import MarginCore
import SwiftUI

/// Bounded, disposable fixtures for the transfer and reflow screens. Never enabled in a user's library.
@MainActor enum TransfersFixture {
    static var enabled: Bool { TestHooks.current.transfers }
    static var reflowEnabled: Bool { enabled && TestHooks.current.reflow }
    static var handwriting: [IndexedWord]? {
        guard reflowEnabled else { return nil }
        guard !TestHooks.current.reflowNoWords else { return [] }
        return (0..<4).map { IndexedWord(text: "word\($0)", rect: CGRect(x: 330 + $0 * 58, y: 300, width: 42, height: 24)) }
    }

    static func seed(library: LibraryStore, document: NotebookDocument) throws {
        guard enabled else { return }
        if reflowEnabled {
            let page = document.notebook.pages[0].id
            try document.apply(.remove(try document.content(for: page).elements.map(\.id)), to: page)
            let words: [CanvasElement] = (0..<4).map { word in
                .stroke(.wave(x: Float(330 + word * 58), y: 312, count: 24, step: 1.75, height: 10, frequency: 0.8, color: .inkBlue, width: 2.5))
            }
            try document.apply(.add(words), to: page)
        }
        _ = try document.addPage()
        try document.save()
        if let words = handwriting {
            let page = document.notebook.pages[0]
            let indexer = SearchIndexer(index: try SearchIndex(rootURL: library.rootURL))
            try indexer.seedHandwriting(notebookID: document.notebook.id, page: page,
                                        content: document.content(for: page.id), words: words)
        }
        let package = LibraryStore.packageURL(rootURL: library.rootURL, notebookID: document.notebook.id)
        if TestHooks.current.unreadableExport {
            let page = document.notebook.pages[1].id
            try Data("unreadable page fixture".utf8).write(to: package.appending(path: "pages/\(page).json"), options: .atomic)
        }
    }

    static func seedSkippedTitle(editor: EditorState, library: LibraryStore) async {
        guard enabled, TestHooks.current.skippedTitle else { return }
        do {
            let doc = editor.document, id = doc.notebook.id
            _ = editor.change {
                try doc.setBookmark("Older undo step", forPage: doc.notebook.pages[0].id)
                try doc.setTitle("Local title")
            }
            try doc.save()
            // A small second library sends a real incoming title record. The live undo stack stays intact.
            let root = library.rootURL.appending(path: "TitlePeer")
            let notebooks = root.appending(path: "Notebooks")
            try FileManager.default.createDirectory(at: notebooks, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: LibraryStore.packageURL(rootURL: library.rootURL, notebookID: id),
                                            to: notebooks.appending(path: "\(id).margin"))
            let peer = LibraryStore(rootURL: root)
            try peer.load()
            let remote = try peer.openNotebook(id)
            try remote.setTitle("Remote title")
            let records = peer.outgoingRecords(for: [.notebook(id)]).values.compactMap { $0 }
            let result = await library.applyIncoming(records)
            editor.didApplySyncMerge(trashNotices: result.trashNotices[id] ?? [])
        } catch { editor.errorMessage = error.localizedDescription }
    }

    static func importFixture(library: LibraryStore) async throws -> URL {
        let root = library.rootURL.appending(path: "ImportFixture")
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try store.load()
        let notebook = try store.createNotebook(title: "Large import", coverColor: .inkBlue)
        let doc = try store.openNotebook(notebook.id)
        for _ in 1..<200 { _ = try doc.addPage() }
        try doc.save()
        let source = try store.exportSource(notebook.id)
        return try await NotebookExporter.exportBundle(source, into: root)
    }

    /// Holds the real import after ten pages until Cancel, with a finite timeout if automation aborts.
    /// Cancellation releases the worker immediately; production imports never use this gate.
    final class ImportGate: Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        func progress(_ done: Int, _ total: Int) {
            if done == 10 && total == 200 { _ = semaphore.wait(timeout: .now() + 30) }
        }
        func release() { semaphore.signal() }
    }
}

extension LibraryView {
    /// In the "+ New" menus: imports a generated bundle or PDF as a picked file would.
    @ViewBuilder var fixtureImportButtons: some View {
        if TransfersFixture.enabled {
            Button("Import large bundle fixture") {
                Task {
                    do { importFiles([try await TransfersFixture.importFixture(library: session.library)]) }
                    catch { session.errorMessage = error.localizedDescription }
                }
            }.accessibilityIdentifier("importBundleFixture")
        }
        if TestHooks.current.pdfPages > 0 {
            Button("Import PDF fixture") {
                do { importFiles([try PDFFixture.make()]) } catch { session.errorMessage = error.localizedDescription }
            }.accessibilityIdentifier("importPDFFixture")
        }
    }
}
#endif
