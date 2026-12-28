import MarginCore
import Synchronization
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// One export at a time for a sheet: runs it off the main actor, reports progress, keeps "export what you can"
/// (unreadable pages are named, not fatal), cancels cleanly (the core writes through a temp file, so nothing
/// half-written is left), then shares (iOS) or saves (Mac). Shared by the V3.5 sheet and the compact form.
@MainActor @Observable final class ExportRunner {
    struct Request: Equatable {
        var kind: ExportKind = .pdf
        /// nil = the whole notebook.
        var pageIDs: [UUID]? = nil
        /// false = lines, dots and grids are left out (PDF and image only).
        var includeTemplate = true
        /// As typed; made safe by `ExportFileName.resolve`. Empty = the title.
        var fileName = ""
    }

    let session: AppSession
    let notebookID: UUID
    private(set) var running = false
    private(set) var preparingShare = false
    private(set) var done = 0
    private(set) var total = 1
    @ObservationIgnored private var started = SuspendingClock.now
    /// Changes with `done`: the estimate is made again at every page.
    var timeLeft: String? { TimeLeft.text(fraction: Double(done) / Double(max(1, total)), elapsed: started.duration(to: .now)) }
    var output: URL?
    var message: String?
    /// "Pages 4 and 9 couldn't be read and are blank." for the last export, if any.
    private(set) var unreadableNote: String?
    var sharing: SharedExport?
    private(set) var lastRequest = Request()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var workFolder: URL?
    @ObservationIgnored private var announcedQuarter = 0

    init(session: AppSession, notebookID: UUID) { self.session = session; self.notebookID = notebookID }

    var busy: Bool { running || preparingShare }

    func cancel() { task?.cancel() }

    func start(_ request: Request) {
        lastRequest = request
        #if os(macOS)
        startedIn = NSApp.keyWindow
        #endif
        running = true; started = .now; message = nil; done = 0; output = nil; announcedQuarter = 0
        announce("Export started.")
        task = Task {
            do {
                let whole = try await session.shared.exportSource(notebookID)
                var source = request.pageIDs.map { whole.restricted(to: Set($0)) } ?? whole
                if !request.includeTemplate && request.kind.offersPaperOption { source = source.withoutPaperTemplate() }
                let count = source.notebook.pages.count
                guard count > 0 else { throw ExportError.invalidPageRange }
                total = count
                let folder = FileManager.default.temporaryDirectory.appending(path: "MarginExport-\(UUID())")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                if let old = workFolder { try? FileManager.default.removeItem(at: old) }
                workFolder = folder
                let name = ExportFileName.resolve(request.fileName, title: source.notebook.title, kind: request.kind, pageCount: count)
                let kind = request.kind, pages = source
                let testDelay = TestHooks.current.transferTest
                let (result, unreadable) = try await withProgress(progressed) { progress in
                    let job = Task.detached(priority: .userInitiated) {
                        // UI tests: a deterministic cancellation window. A constant false in release.
                        if testDelay { try await Task.sleep(for: .seconds(2)) }
                        // A damaged page is exported blank and named afterwards, instead of failing the whole export.
                        let unreadable = Mutex<[Int]>([])
                        let report: NotebookExporter.UnreadablePageHandler = { n in unreadable.withLock { $0.append(n) } }
                        let url: URL
                        switch kind {
                        case .bundle:
                            let made = try await NotebookExporter.exportBundle(pages, into: folder, progress: progress, onUnreadablePage: report)
                            // The core names the folder after the title; use the typed name (same temp folder, so atomic).
                            let named = folder.appending(path: name, directoryHint: .isDirectory)
                            if made.lastPathComponent != name { try FileManager.default.moveItem(at: made, to: named); url = named } else { url = made }
                        case .image:
                            // One page gives "Name.png"; the exporter adds the extension itself.
                            let base = name.hasSuffix(".png") ? String(name.dropLast(4)) : name
                            url = try await NotebookExporter.exportImages(pages, named: base, into: folder, progress: progress, onUnreadablePage: report)
                        case .pdf:
                            url = folder.appending(path: name)
                            try await NotebookExporter.exportPDF(pages, to: url, progress: progress, onUnreadablePage: report)
                        }
                        return (url, unreadable.withLock { $0 })
                    }
                    return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                }
                try Task.checkCancellation()
                output = result; running = false
                unreadableNote = TransferMessage.unreadable(unreadable)
                announce(unreadableNote.map { "Export ready. \($0)" } ?? "Export ready.")
                if !TestHooks.current.transferTest { share(result) }
            } catch is CancellationError {
                stopped("Export canceled.")
            } catch ExportError.restrictedBundle {
                stopped(TransferMessage.bundleAllPages)
            } catch {
                stopped("The export didn't finish. \(error.localizedDescription)")
            }
        }
    }

    private func stopped(_ text: String) {
        message = text
        running = false
        announce(text)
    }

    private func progressed(_ count: Int, _ countTotal: Int) {
        guard running else { return }
        done = count; total = countTotal
        // VoiceOver hears each quarter, not every page.
        let quarter = countTotal > 0 ? count * 4 / countTotal : 0
        if quarter > announcedQuarter, quarter < 4 {
            announcedQuarter = quarter
            announce("Exported \(count) of \(countTotal) pages.")
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    /// The sheet closed: stop a running export and delete its temp files once any share has finished copying.
    func tearDown() {
        let pending = task, folder = workFolder
        pending?.cancel()
        Task.detached(priority: .utility) {
            // A share/save may still be copying files when its window closes.
            // Release the source only after that operation has finished.
            await pending?.value
            if let folder { try? FileManager.default.removeItem(at: folder) }
        }
    }

    #if os(macOS)
    /// The sheet the export was started from; the one in front if that is gone.
    @ObservationIgnored private weak var startedIn: NSWindow?
    private var host: NSWindow? {
        var window = startedIn?.isVisible == true ? startedIn : NSApp.keyWindow ?? NSApp.mainWindow
        while let sheet = window?.attachedSheet { window = sheet }
        return window
    }
    #endif

    /// iOS: the share sheet (folders are zipped first). Mac: the save panel.
    func share(_ url: URL) {
        #if os(iOS)
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if !isFolder { sharing = SharedExport(url: url); return }
        preparingShare = true
        task = Task {
            defer { preparingShare = false }
            do {
                let zip = try await Task.detached(priority: .utility) {
                    var coordinationError: NSError?
                    var copyError: Error?
                    let destination = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).zip")
                    if FileManager.default.fileExists(atPath: destination.path) { return destination }
                    NSFileCoordinator().coordinate(readingItemAt: url, options: .forUploading, error: &coordinationError) { zipped in
                        do { try FileManager.default.copyItem(at: zipped, to: destination) } catch { copyError = error }
                    }
                    if let error = coordinationError ?? copyError { throw error }
                    return destination
                }.value
                sharing = SharedExport(url: zip)
            } catch { message = "The export is ready, but it can't be shared right now. \(error.localizedDescription)" }
        }
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.canCreateDirectories = true
        preparingShare = true
        let answered: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            guard response == .OK, let destination = panel.url else { preparingShare = false; return }
            task = Task {
                defer { self.preparingShare = false }
                do {
                    try await Task.detached(priority: .utility) {
                        let access = destination.startAccessingSecurityScopedResource()
                        defer { if access { destination.stopAccessingSecurityScopedResource() } }
                        // The save panel has already confirmed replacement.
                        if FileManager.default.fileExists(atPath: destination.path) {
                            let replacement = destination.deletingLastPathComponent().appending(path: ".MarginReplacement-\(UUID())")
                            defer { try? FileManager.default.removeItem(at: replacement) }
                            try FileManager.default.copyItem(at: url, to: replacement)
                            _ = try FileManager.default.replaceItemAt(destination, withItemAt: replacement)
                        }
                        else { try FileManager.default.copyItem(at: url, to: destination) }
                    }.value
                    self.message = "Export saved."
                } catch { self.message = "The export couldn't be saved. \(error.localizedDescription)" }
            }
        }
        // On the export's own sheet: as a window of its own it can open behind that sheet, where nobody sees it, and the
        // sheet waits for it.
        if let host { panel.beginSheetModal(for: host) { answered($0) } } else { panel.begin { answered($0) } }
        #endif
    }

    #if DEBUG
    /// UI tests: import the bundle just exported (round trip).
    func importOutputForTests() {
        guard let output else { return }
        Task {
            do { _ = try await session.library.importBundle(at: output); message = "Bundle imported as a new notebook." }
            catch { message = TransferMessage.importError(error) }
        }
    }
    #endif
}

struct SharedExport: Identifiable { let id = UUID(); let url: URL }

#if os(iOS)
struct ExportShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
