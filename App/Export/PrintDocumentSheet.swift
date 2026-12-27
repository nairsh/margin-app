import MarginCore
import PDFKit
import SwiftUI

/// "Print…": makes the notebook's PDF (the same one Export makes) off the main actor, then opens the system's print
/// panel with it. Closing the panel closes the sheet.
struct PrintDocumentSheet: View {
    let session: AppSession
    let notebookID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var done = 0
    @State private var total = 0
    @State private var problem: String?

    var body: some View {
        MSheet {
            MSheetHeader(title: "Print", cancel: { dismiss() }, cancelIdentifier: "printCancel")
        } content: {
            if let problem {
                Text(problem).mText(.body).foregroundStyle(DS.token.textPrimary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("printMessage")
            } else {
                Text(total > 1 ? "Preparing page \(min(done + 1, total)) of \(total)…" : "Preparing…")
                    .mText(.body).monospacedDigit().foregroundStyle(DS.token.textSecondary)
                ProgressView(value: Double(done), total: Double(max(1, total))).tint(DS.token.accentFill)
            }
        }
        .frame(idealWidth: 400)
        .accessibilityElement(children: .contain).accessibilityIdentifier("printSheet")
        .presentationBackground(DS.token.surfaceRaised)
        .presentationSizing(.form.fitted(horizontal: true, vertical: true))
        .task { await run() }
    }

    private func run() async {
        let file = FileManager.default.temporaryDirectory.appending(path: "MarginPrint-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let source = try await session.shared.exportSource(notebookID)
            total = source.notebook.pages.count
            try await withProgress({ done = $0; total = $1 }) { progress in
                let job = Task.detached(priority: .userInitiated) {
                    // A damaged page prints blank instead of stopping the rest, as in Export.
                    try await NotebookExporter.exportPDF(source, to: file, progress: progress, onUnreadablePage: { _ in })
                }
                try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            }
            try Task.checkCancellation()
            try await showPanel(file, title: source.notebook.title)
            dismiss()
        } catch is CancellationError {
        } catch { problem = "This document couldn't be printed. \(error.localizedDescription)" }
    }

    /// Returns when the panel has closed.
    private func showPanel(_ file: URL, title: String) async throws {
        #if os(iOS)
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = title
        info.outputType = .general
        controller.printInfo = info
        controller.printingItem = file
        defer { controller.printingItem = nil }
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            let shown = controller.present(animated: true) { _, _, error in
                if let error { result.resume(throwing: error) } else { result.resume() }
            }
            if !shown { result.resume(throwing: CocoaError(.featureUnsupported)) }
        }
        #else
        guard let operation = PDFDocument(url: file)?.printOperation(for: .shared, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        operation.jobTitle = title
        operation.run()
        #endif
    }
}
