import MarginCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A `.marginexport` folder; declared in project.yml, so Files shows it as one document.
    static let marginExport = UTType(exportedAs: "com.nairsh.margin.export", conformingTo: .package)
}

/// The import queue of one window: PDFs, images (a one-page document each) and Margin exports go in one after another,
/// in the order they came, into the folder that was open. It outlives the library page, so an import goes on while a
/// notebook is open. The work itself runs off the main actor in the core, and a cancel leaves nothing of the file it
/// stopped.
@MainActor @Observable final class ImportController {
    private(set) var batch: LibraryImport?
    var showsReport = false
    /// Weak: the session owns this. A running import holds it, so closing the window doesn't stop one.
    @ObservationIgnored private weak var session: AppSession?
    @ObservationIgnored private var task: Task<Void, Never>?
    private struct Item {
        enum Source { case file(URL), scan(ScannedPages) }
        let source: Source, folder: UUID?
        var url: URL? { if case .file(let url) = source { url } else { nil } }
    }
    @ObservationIgnored private var queue: [Item] = []
    /// The user sent the running import to the background: it neither opens a document nor comes back by itself.
    @ObservationIgnored private var hidden = false
    /// Imports asked for while a cancelled one is still stopping: they start after it instead of ending with it.
    @ObservationIgnored private var afterCancel: [() -> Void] = []

    /// Scans, and copies another app handed over, that aren't in the library: it failed (a full disk) or was cancelled.
    /// They may exist nowhere else, so the report offers to try again; closing it lets them go.
    private var failedItems: [Item] = []
    var canRetry: Bool { !failedItems.isEmpty }
    /// Protected PDFs of this import, by their place in the results: the report asks for their password.
    @ObservationIgnored private var locked: [Int: Item] = [:]
    private func keep(_ item: Item) {
        if item.url.map(PickedFile.isInboxCopy) ?? true { failedItems.append(item) }
    }
    private func name(of item: Item) -> String {
        switch item.source {
        case .file(let url): url.lastPathComponent
        case .scan(let scan): scan.title
        }
    }

    init(session: AppSession) { self.session = session }

    func cancel() { task?.cancel() }

    func dismissReport() {
        showsReport = false
        if batch?.finished == false { hidden = true }
        if batch?.finished == true {
            batch = nil
            for url in (failedItems + locked.values).compactMap(\.url) { PickedFile.discardInboxCopy(url) }
            failedItems = []
            locked = [:]
        }
    }

    /// The password for a protected PDF of the report. The only file asked for opens, like any other import of one.
    func unlock(_ index: Int, password: String) async {
        guard let session, let item = locked[index], let url = item.url, let started = batch?.started, batch?.unlocking == nil else { return }
        batch?.unlocking = index
        let result: LibraryImport.Result
        var imported: UUID?
        do {
            imported = try await PickedFile.withAccess(to: url) {
                let copy = try await UnlockedPDF.write(url, password: password)
                defer { try? FileManager.default.removeItem(at: copy) }
                return try await session.library.importPDF(at: copy, title: url.deletingPathExtension().lastPathComponent, folderID: item.folder).id
            }
            result = .warning("Imported without its password. Your own file is still protected.")
        } catch PDFError.passwordProtected { result = .locked(wrongPassword: true) }
        catch { result = .failed(error.localizedDescription) }
        guard batch?.started == started else { return }
        batch?.unlocking = nil
        batch?.results[index] = result
        if case .locked = result { return }
        locked[index] = nil
        guard let imported else { return keep(item) }
        PickedFile.discardInboxCopy(url)
        if batch?.names.count == 1 {
            dismissReport()
            session.open(imported)?.notice = EditorNotice(text: "This copy has no password. Your own file is still protected.")
        }
    }

    func retry() {
        let items = failedItems
        failedItems = []
        dismissReport()
        for item in items { start([item], named: [name(of: item)], folder: item.folder, opensWhenDone: items.count == 1) }
    }

    /// "Open in Margin" from Files, Mail or Safari. One file opens as soon as it is in; the report shows when it takes
    /// a moment, when something went wrong, or for several files.
    func open(_ urls: [URL]) {
        start(urls.map { Item(source: .file($0), folder: nil) }, named: urls.map(\.lastPathComponent), folder: nil, opensWhenDone: true)
    }

    /// Pages from the camera: a new document, opened when it is in.
    func open(_ scan: ScannedPages, into folder: UUID?) {
        start([Item(source: .scan(scan), folder: folder)], named: [scan.title], folder: folder, opensWhenDone: true)
    }

    func start(_ picked: [URL], into folder: UUID?) {
        var urls = picked
        #if DEBUG
        if TestHooks.current.mixedImport, let session { urls.append(session.library.rootURL.appending(path: "Unreadable fixture.pdf")) }
        #endif
        start(urls.map { Item(source: .file($0), folder: folder) }, named: urls.map(\.lastPathComponent), folder: folder, opensWhenDone: false)
    }

    private func start(_ items: [Item], named names: [String], folder: UUID?, opensWhenDone: Bool) {
        guard !items.isEmpty, let session else { return }
        if task?.isCancelled == true {
            afterCancel.append { [weak self] in self?.start(items, named: names, folder: folder, opensWhenDone: opensWhenDone) }
            return
        }
        queue += items
        // Files that come while an import runs join it: its sheet comes back with their names.
        guard task == nil else {
            batch?.names += names
            showsReport = true
            return
        }
        hidden = false
        locked.values.forEach(keep)   // of a report that is still open
        locked = [:]
        batch = LibraryImport(names: names, folderID: folder, destination: session.library.folderPathText(to: folder) ?? "Home")
        let opensBenchmark = TestHooks.current.pdfPages == 500
        showsReport = !opensBenchmark && !opensWhenDone
        if opensWhenDone {
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                if task != nil, !hidden { showsReport = true }
            }
        }
        task = Task {
            defer {
                task = nil
                queue = []
                let next = afterCancel
                afterCancel = []
                for start in next { start() }
            }
            var imported: [UUID] = []
            while !Task.isCancelled, let item = queue.first {
                do {
                    let start = ContinuousClock.now
                    let (id, warning) = try await importItem(item, library: session.library)
                    imported.append(id)
                    batch?.results.append(warning.map(LibraryImport.Result.warning) ?? .imported)
                    #if DEBUG
                    if opensBenchmark {
                        session.open(id)
                        session.editor?.notice = EditorNotice(text: "Import + open: \(start.duration(to: .now)); memory: \(PDFFixture.memoryMB) MB")
                        print("[app-bench] \(session.editor?.notice?.text ?? "")")
                    }
                    #endif
                } catch is CancellationError { break }
                catch PDFError.passwordProtected { batch?.results.append(.locked(wrongPassword: false)) }
                catch { batch?.results.append(.failed(item.url.map(Self.isFolder) == true ? TransferMessage.importError(error) : error.localizedDescription)) }
                batch?.pageProgress = nil
                if case .locked = batch?.results.last { locked[(batch?.results.count ?? 1) - 1] = item }
                else if batch?.results.last?.kind == .failed { keep(item) } else { item.url.map(PickedFile.discardInboxCopy) }
                queue.removeFirst()
            }
            if Task.isCancelled { queue.forEach(keep) }   // the one that was stopped, and those behind it
            if Task.isCancelled && batch?.results.isEmpty == true && failedItems.isEmpty {
                showsReport = false
                batch = nil
            } else {
                batch?.cancelled = Task.isCancelled
                batch?.finished = true
                let clean = batch?.results.allSatisfy { $0.kind == .imported } == true
                if clean, !hidden, opensBenchmark || (opensWhenDone && imported.count == 1) {
                    showsReport = false
                    batch = nil
                    if opensWhenDone, let id = imported.first { session.open(id) }
                } else if !hidden {
                    showsReport = true
                }
            }
        }
    }

    private static func isFolder(_ url: URL) -> Bool {
        url.pathExtension == UTType.marginExport.preferredFilenameExtension || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// The new notebook, and what to warn about.
    private func importItem(_ item: Item, library: LibraryStore) async throws -> (UUID, warning: String?) {
        switch item.source {
        case .scan(let scan): (try await importImages(scan, title: scan.title, folder: item.folder, library: library), nil)
        case .file(let url): try await PickedFile.withAccess(to: url) { try await importFile(url, folder: item.folder, library: library) }
        }
    }

    private func importFile(_ url: URL, folder: UUID?, library: LibraryStore) async throws -> (UUID, warning: String?) {
        let title = url.deletingPathExtension().lastPathComponent
        if Self.isFolder(url) {
            let result = try await importBundle(url, folder: folder, library: library)
            return (result.notebook.id, TransferMessage.warning(result))
        }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            let image = try await PickedFile.read(url)
            return (try await importImages(ScannedPages(image: image), title: title, folder: folder, library: library), nil)
        }
        return (try await library.importPDF(at: url, title: title, folderID: folder).id, nil)
    }

    private func importImages(_ images: ScannedPages, title: String, folder: UUID?, library: LibraryStore) async throws -> UUID {
        let pdf = try await images.writePDF()
        defer { try? FileManager.default.removeItem(at: pdf) }
        return try await library.importPDF(at: pdf, title: title, folderID: folder).id
    }

    private func importBundle(_ url: URL, folder: UUID?, library: LibraryStore) async throws -> ImportResult {
        let index = batch?.results.count
        #if DEBUG
        let gate = TransfersFixture.enabled ? TransfersFixture.ImportGate() : nil
        #endif
        let progress: @Sendable (Int, Int) -> Void = { done, total in
            Task { @MainActor in
                guard let batch = self.batch, !batch.finished, batch.results.count == index else { return }
                self.batch?.pageProgress = (done, total)
            }
            #if DEBUG
            gate?.progress(done, total)
            #endif
        }
        #if DEBUG
        return try await withTaskCancellationHandler {
            try await library.importBundle(at: url, folderID: folder, progress: progress)
        } onCancel: { gate?.release() }
        #else
        return try await library.importBundle(at: url, folderID: folder, progress: progress)
        #endif
    }
}
