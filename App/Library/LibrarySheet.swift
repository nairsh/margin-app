import MarginCore
import SwiftUI

/// Every sheet the library can show; one at a time (`LibraryView.sheet`). Asked for a second one, SwiftUI drops it, so
/// there is one place to ask. Not here: the import report (`ImportController` brings it back while an import runs), the
/// file and camera pickers, and what the Mac draws inside its window (`LibraryOverlay`).
enum LibrarySheet: Identifiable {
    /// The tags of these documents.
    case tags(Set<UUID>)
    case folders(FolderSheetRequest), export(NotebookSummary), flashcards(NotebookSummary)
    case print(UUID), info(UUID), saveCopy(UUID), template(UUID)
    /// nil: a new one.
    case smartFolder(SmartFolder?)
    case restore(BackupSheetModel)
    #if os(iOS)
    case settings, newNotebook, newDocument, newFolder(parent: UUID?)
    #endif

    var id: String {
        switch self {
        case .tags: "tags"
        case .folders(let request): "folders-\(request.id)"
        case .export(let notebook): "export-\(notebook.id)"
        case .flashcards(let notebook): "flashcards-\(notebook.id)"
        case .print(let id): "print-\(id)"
        case .info(let id): "info-\(id)"
        case .saveCopy(let id): "saveCopy-\(id)"
        case .template(let id): "template-\(id)"
        case .smartFolder(let folder): "smart-\(folder?.id.uuidString ?? "new")"
        case .restore(let model): "restore-\(model.id)"
        #if os(iOS)
        case .settings: "settings"
        case .newNotebook: "newNotebook"
        case .newDocument: "newDocument"
        case .newFolder: "newFolder"
        #endif
        }
    }
}

/// What the library asks before it deletes something that can't be brought back.
enum LibraryDeletion {
    case folder(Folder), smartFolder(SmartFolder), tag(Tag)
    /// Documents in Recently Deleted, forever.
    case documents(Set<UUID>)

    var question: String {
        switch self {
        case .folder(let folder): "Delete the folder “\(folder.name)”?"
        case .smartFolder(let folder): "Delete the smart folder “\(folder.name)”?"
        case .tag(let tag): "Delete the tag “\(tag.name)”?"
        case .documents(let ids): ids.count == 1 ? "Delete this document forever?" : "Delete \(ids.count) documents forever?"
        }
    }
    @MainActor func consequence(in library: LibraryStore) -> String {
        switch self {
        case .folder(let folder):
            library.folders.contains { $0.parentID == folder.id }
                ? "Its subfolders are deleted too. The documents in them aren't: they stay in your library, and in any other folder they are in."
                : "Its documents aren't deleted. They stay in your library, and in any other folder they are in."
        case .smartFolder: "The documents it shows stay where they are. This can't be undone."
        case .tag: "The tag comes off every document and page that has it. This can't be undone."
        case .documents(let ids):
            (ids.count == 1 ? library.trashedTitle(ids.first!).map { "“\($0)” goes" } ?? "It goes" : "They go") + " from all your devices. This can't be undone."
        }
    }
    var confirm: (title: String, identifier: String) {
        switch self {
        case .folder: ("Delete Folder", "")
        case .smartFolder: ("Delete Smart Folder", "confirmDeleteSmartFolder")
        case .tag: ("Delete Tag", "")
        case .documents: ("Delete Forever", "confirmDeleteForever")
        }
    }
}

extension LibraryView {
    @ViewBuilder func sheetContent(_ sheet: LibrarySheet) -> some View {
        Group {
            switch sheet {
            case .tags(let ids):
                // The iPhone has no room for the tag editor.
                DocumentTagsSheet(session: session, ids: ids, manage: compact ? nil : { self.sheet = nil; session.openTagEditor() })
            case .folders(let request):
                FolderSheet(session: session, request: request) { if selecting { endSelection() } }
            case .export(let notebook):
                ExportView(session: session, notebookID: notebook.id, currentPageID: nil)
            case .flashcards(let notebook):
                StudyDeckView(session: session, notebookID: notebook.id) { source in
                    self.sheet = nil
                    Task { @MainActor in session.open(SearchHit(notebookID: notebook.id, pageID: source.pageID, source: .typed, matchRects: source.rect.map { [$0] } ?? [])) }
                }
            case .print(let id):
                PrintDocumentSheet(session: session, notebookID: id)
            case .info(let id):
                DocumentInfoSheet(session: session, notebookID: id)
            case .saveCopy(let id):
                SaveCopySheet(session: session, notebookID: id)
            case .template(let id):
                DocumentTemplateSheet(session: session, notebookID: id)
            case .smartFolder(let folder):
                SmartFolderEditor(session: session, folder: folder)
            case .restore(let model):
                RestoreBackupSheet(library: model) { self.sheet = nil }
            #if os(iOS)
            case .settings:
                if compact || typeSize.isAccessibilitySize && workspaceSize == .compact {
                    // iPhone and narrow windows: no room for the section list, so its pages under each other.
                    NavigationStack {
                        ScrollView { SettingsStack(shared: session.shared, openTour: openTourAfterSheet).padding(16) }
                            .mSheetPage("Settings", confirm: { self.sheet = nil }, confirmIdentifier: "settingsDone")
                    }
                } else {
                    SettingsSheet(shared: session.shared, openTour: openTourAfterSheet) { self.sheet = nil }   // R5
                }
            case .newNotebook:
                NewNotebookSheet(session: session, folderID: folderID)
            case .newDocument:
                NewDocumentSheet(session: session, folderID: folderID) { self.sheet = nil }
                    .frame(idealWidth: 600)
                    .presentationBackground(DS.token.surfaceRaised)
                    .presentationSizing(.form.fitted(horizontal: true, vertical: true))
            case .newFolder(let parent):
                NewFolderSheet(session: session, parentID: parent)
            #endif
            }
        }
        .windowSheet()
    }

    /// The sheet goes first, then the tour opens (`openCreatedNotebook`).
    private func openTourAfterSheet() {
        session.perform { session.createdNotebookID = try session.tourNotebook() }
        sheet = nil
    }

    func delete(_ deletion: LibraryDeletion) {
        session.perform {
            switch deletion {
            case .folder(let folder):
                try session.library.deleteFolder(folder.id)
            case .smartFolder(let folder):
                try session.library.deleteSmartFolder(folder.id)
                if location == .smart(folder.id) { location = .home }
            case .tag(let tag):
                try session.library.deleteTag(tag.id)
                if location == .tag(tag.id) { location = .home }
            case .documents(let ids):
                endSelection()
                try session.library.purgeTrashed(ids)
            }
        }
    }
}
