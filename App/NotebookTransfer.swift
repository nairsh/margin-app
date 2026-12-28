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

/// Every export entry point opens this. The V3.5 sheet (N13, M10, B8).
struct ExportView: View {
    let session: AppSession
    let notebookID: UUID
    let currentPageID: UUID?
    /// T5 "Export" of selected pages: only these, in page order. nil = the whole notebook (or the current page).
    let pageIDs: [UUID]?
    @State private var runner: ExportRunner

    init(session: AppSession, notebookID: UUID, currentPageID: UUID?, pageIDs: [UUID]? = nil) {
        self.session = session; self.notebookID = notebookID; self.currentPageID = currentPageID; self.pageIDs = pageIDs
        // Here and not when it appears: the sheet opened empty and then changed its height.
        _runner = State(initialValue: ExportRunner(session: session, notebookID: notebookID))
    }

    var body: some View {
        Group {
            ExportSheet(runner: runner, currentPageID: currentPageID, selectedPageIDs: pageIDs)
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
