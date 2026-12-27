import MarginCore
import SwiftUI
import Synchronization

/// "Save a Copy…" (THE-137): a copy of the document as a file where the person wants it (On My iPad, iCloud Drive, a disk).
/// The document itself stays in the app, with its search, backup and history.
struct SaveCopySheet: View {
    let session: AppSession
    let notebookID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var kind = ExportKind.pdf
    @State private var done = 0
    @State private var total = 1
    @State private var working: Task<Void, Never>?
    @State private var file: URL?
    @State private var choosing = false
    @State private var message: String?
    @State private var folder = FileManager.default.temporaryDirectory.appending(path: "MarginSaveCopy-\(UUID())")

    var body: some View {
        MSheet {
            MSheetHeader(title: "Save a Copy", cancel: { dismiss() }, confirmTitle: "Choose Place…", confirmDisabled: working != nil, confirm: make,
                         cancelIdentifier: "saveCopyCancel", confirmIdentifier: "saveCopyConfirm")
        } content: {
            MSegmented(items: [.init(id: ExportKind.pdf, title: "PDF", identifier: "saveCopyPDF"), .init(id: .bundle, title: "Margin file", identifier: "saveCopyBundle")],
                       selection: $kind, fillsWidth: true)
                .disabled(working != nil)
            Text(kind == .pdf ? "Any app can open it. Your writing can't be edited in it." : "Everything stays editable when you import it into Margin again.")
                .mText(.callout).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
            Text("The document stays in Margin. Later changes don't go into the copy.")
                .mText(.caption).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
            if working != nil { ProgressView(value: Double(done), total: Double(max(1, total))).tint(DS.token.accentFill) }
            if let message {
                Text(message).mText(.callout).foregroundStyle(DS.token.textPrimary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("saveCopyMessage")
            }
        }
        .frame(idealWidth: 420)
        .accessibilityElement(children: .contain).accessibilityIdentifier("saveCopySheet")
        .presentationBackground(DS.token.surfaceRaised)
        .presentationSizing(.form.fitted(horizontal: true, vertical: true))
        .fileMover(isPresented: $choosing, file: file) { result in
            switch result {
            // A warning about blank pages stays up to be read.
            case .success: if message == nil { dismiss() }
            case .failure(let error): message = "The copy couldn't be saved. \(error.localizedDescription)"
            }
        }
        .onDisappear {
            working?.cancel()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func make() {
        message = nil; done = 0
        let kind = kind, folder = folder
        working = Task {
            defer { working = nil }
            do {
                let source = try await session.shared.exportSource(notebookID)
                total = source.notebook.pages.count
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let to = folder.appending(path: ExportFileName.resolve("", title: source.notebook.title, kind: kind, pageCount: total))
                let unreadable = try await withProgress({ done = $0; total = $1 }) { progress in
                    let job = Task.detached(priority: .userInitiated) {
                        let blank = Mutex(0)
                        if kind == .pdf {
                            try await NotebookExporter.exportPDF(source, to: to, progress: progress) { _ in blank.withLock { $0 += 1 } }
                        } else {
                            let made = try await NotebookExporter.exportBundle(source, into: folder, progress: progress) { _ in blank.withLock { $0 += 1 } }
                            if made.lastPathComponent != to.lastPathComponent { try FileManager.default.moveItem(at: made, to: to) }
                        }
                        return blank.withLock { $0 }
                    }
                    return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                }
                try Task.checkCancellation()
                // A copy with a hole in it must not look complete.
                if unreadable > 0 { message = "\(pageCountText(unreadable)) couldn't be read and will be blank in the copy." }
                file = to
                choosing = true
            } catch is CancellationError {} catch { message = "The copy couldn't be made. \(error.localizedDescription)" }
        }
    }
}
