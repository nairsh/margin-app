import MarginCore
import Synchronization
import SwiftUI
import UniformTypeIdentifiers

enum TransferMessage {
    static func importError(_ error: Error) -> String {
        switch error as? ExportError {
        case .unsupportedFormatVersion: "This file was made by a newer Margin. Update Margin, then import it again."
        case .invalidBundle: "This isn't a complete Margin file. Check that it has finished downloading, then try again."
        default: "This file couldn't be imported. \(error.localizedDescription)"
        }
    }

    /// Why a Margin file can't be made of some pages only (`ExportKind.allowsPageSubset`).
    static let bundleAllPages = "A Margin file always includes every page, with its recordings, flashcards and original PDFs."

    /// What an imported export lacks.
    static func warning(_ result: ImportResult) -> String? {
        let missing = result.missingFiles == 0 ? nil : result.missingFiles == 1 ? "1 file (a PDF, image or recording) is missing from this export."
            : "\(result.missingFiles) files (PDFs, images or recordings) are missing from this export."
        let all = [unreadable(result.unreadablePages), missing].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }

    /// "Page 4 couldn't be read and is blank." / "Pages 2, 4 and 9 couldn't be read and are blank." nil when none.
    static func unreadable(_ pages: [Int]) -> String? {
        let numbers = pages.sorted().map(String.init)
        guard let last = numbers.last else { return nil }
        if numbers.count == 1 { return "Page \(last) couldn't be read and is blank." }
        return "Pages \(numbers.dropLast().joined(separator: ", ")) and \(last) couldn't be read and are blank."
    }
}

/// Every export entry point opens this. The workspace (iPad, Mac): the V3.5 sheet (N13, M10, B8). The phone layout
/// (iPhone, narrow iPad windows) keeps the form below (owner decision 5).
struct ExportView: View {
    let session: AppSession
    let notebookID: UUID
    let currentPageID: UUID?
    /// T5 "Export" of selected pages: only these, in page order. nil = the whole notebook (or the current page).
    let pageIDs: [UUID]?
    @Environment(\.mPhoneLayout) private var phoneLayout
    @State private var runner: ExportRunner

    init(session: AppSession, notebookID: UUID, currentPageID: UUID?, pageIDs: [UUID]? = nil) {
        self.session = session; self.notebookID = notebookID; self.currentPageID = currentPageID; self.pageIDs = pageIDs
        // Here and not when it appears: the sheet opened empty and then changed its height.
        _runner = State(initialValue: ExportRunner(session: session, notebookID: notebookID))
    }

    var body: some View {
        Group {
            if phoneLayout {
                CompactExportForm(runner: runner, currentPageID: currentPageID, pageIDs: pageIDs)
            } else {
                ExportSheet(runner: runner, currentPageID: currentPageID, selectedPageIDs: pageIDs)
            }
        }
        .onDisappear { runner.tearDown() }
        .interactiveDismissDisabled(runner.busy)
        .sheet(item: Binding(get: { runner.sharing }, set: { runner.sharing = $0 })) { item in
            #if os(iOS)
            ExportShareSheet(url: item.url).windowSheet()
            #endif
        }
    }
}

/// The compact-width export form (V2 layout, unchanged).
private struct CompactExportForm: View {
    @Bindable var runner: ExportRunner
    let currentPageID: UUID?
    var pageIDs: [UUID]?
    @Environment(\.dismiss) private var dismiss
    @State private var kind = ExportKind.pdf
    @State private var currentOnly = false

    var body: some View {
        NavigationStack {
            Form {
                if runner.running {
                    Section {
                        ProgressView("Exporting \(runner.done) of \(pageCountText(runner.total))…", value: Double(runner.done), total: Double(max(1, runner.total))).accessibilityIdentifier("exportProgress")
                        Button("Cancel Export", role: .cancel) { runner.cancel() }.accessibilityIdentifier("cancelExportButton")
                    }
                } else if let output = runner.output {
                    Section {
                        Label("Your export is ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green).accessibilityIdentifier("exportReady")
                        Text(output.lastPathComponent).font(.callout)
                        if let note = runner.unreadableNote {
                            Label(note, systemImage: "exclamationmark.triangle").font(.callout).accessibilityIdentifier("exportUnreadablePages")
                        }
                        Button("Share / Save…", systemImage: "square.and.arrow.up") { runner.share(output) }.disabled(runner.preparingShare).accessibilityIdentifier("shareExportButton")
                        if runner.preparingShare { ProgressView("Preparing to share…") }
                        Button("Export again") { runner.output = nil }.disabled(runner.preparingShare)
                        #if DEBUG
                        if TestHooks.current.reset, kind == .bundle {
                            Button("Import exported bundle") { runner.importOutputForTests() }.accessibilityIdentifier("importExportedFixture")
                        }
                        #endif
                    }
                } else {
                    Section("Format") {
                        Picker("Export as", selection: $kind) {
                            Text("PDF").tag(ExportKind.pdf)
                            Text("Margin file").tag(ExportKind.bundle)
                        }.pickerStyle(.inline).accessibilityIdentifier("exportFormat")
                        if pageIDs != nil, kind == .bundle {
                            Text(TransferMessage.bundleAllPages).font(.callout).accessibilityIdentifier("exportBundleAllPages")
                        } else if let pageIDs {
                            Text(pageIDs.count == 1 ? "1 selected page" : "\(pageIDs.count) selected pages").font(.callout).accessibilityIdentifier("exportSelectedPages")
                        } else if kind == .pdf, currentPageID != nil {
                            Toggle("Current page only", isOn: $currentOnly).accessibilityIdentifier("exportCurrentPage")
                        }
                        Text(kind == .pdf ? "Your pages as they look, to read, print or share." : "Everything stays editable: ink, text, images, tags, links and the original PDFs. Page history isn't included.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Section { Button("Export", systemImage: "square.and.arrow.up") { start() }
                        .disabled(pageIDs != nil && kind == .bundle).accessibilityIdentifier("startExportButton") }
                }
                if let message = runner.message {
                    Section {
                        Text(message).font(.callout).accessibilityIdentifier("exportMessage")
                    }
                }
            }.mSheetPage(pageIDs == nil ? "Export Notebook" : "Export Pages", confirmDisabled: runner.busy, confirm: { dismiss() })
        }
        .macSheetFrame(minWidth: 300, idealWidth: 500, minHeight: 440, idealHeight: 580)
    }

    private func start() {
        let pages = pageIDs ?? (kind == .pdf && currentOnly ? currentPageID.map { [$0] } : nil)
        runner.start(.init(kind: kind, pageIDs: pages))
    }
}
