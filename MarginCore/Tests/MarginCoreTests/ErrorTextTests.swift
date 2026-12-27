import Foundation
import Testing
@testable import MarginCore

/// Goes through `any Error`, as the app does, so a lost `LocalizedError` conformance fails here.
private func text(_ error: any Error) -> String { error.localizedDescription }

@Test func storageErrorText() {
    let id = UUID()
    #expect(text(StorageError.unsupportedFormatVersion(found: 2, supported: 1))
        == "This was saved by a newer Margin. Update Margin to open it. Nothing was changed.")
    #expect(text(StorageError.unsupportedFormatVersion(found: 0, supported: 1))
        == "This was saved in a format Margin can't read. Nothing was changed.")
    #expect(text(StorageError.corruptFile(URL(filePath: "/tmp/a/library.json")))
        == "The list of your folders and tags is damaged and couldn't be read. It was left unchanged.")
    #expect(text(StorageError.corruptFile(URL(filePath: "/tmp/a/notebook.json")))
        == "One of Margin's files is damaged and couldn't be read. It was left unchanged.")
    #expect(text(StorageError.corruptPage(id)) == "This page is damaged and couldn't be read. It was left unchanged.")
    #expect(text(StorageError.notebookNotFound(id)) == "This notebook couldn't be found.")
    #expect(text(StorageError.pageNotFound(id)) == "This page couldn't be found.")
    #expect(text(StorageError.notebookDeleted(id)) == "This notebook was permanently deleted.")
    #expect(text(StorageError.libraryNotLoaded)
        == "Your folders and tags couldn't be loaded, so they can't be changed. This protects what's saved.")
    #expect(text(StorageError.folderCycle) == "A folder can't be moved into itself or one of its subfolders.")
    #expect(text(StorageError.tagNameTaken("Maths")) == "A tag named “Maths” already exists.")
    #expect(text(StorageError.tagNameTaken("  ")) == "Give the tag a name.")
    #expect(text(StorageError.lastPage) == "A notebook needs at least one page.")
}

@Test func otherErrorText() {
    #expect(text(HistoryError.versionNotFound) == "This version couldn't be found.")
    #expect(text(HistoryError.incompleteVersion(missing: 2))
        == "Parts of this version are missing. You can still restore it as a copy.")
    #expect(text(HistoryError.historyUnavailable)
        == "History is unavailable. Your current page is safe. Try Restore as Copy to recover this version.")
    #expect(text(ExportError.invalidPageRange) == "Choose pages that are in this notebook.")
    #expect(text(ExportError.unsupportedFormatVersion(found: 2, supported: 1))
        == "This file was made by a newer Margin. Update Margin, then import it again.")
    #expect(text(ExportError.invalidBundle("bad pageCount"))
        == "This isn't a complete Margin file, or part of it is damaged.")
    #expect(text(ExportError.restrictedBundle)
        == "A Margin file always includes every page, with its recordings, flashcards and original PDFs.")
    #expect(text(SyncError.newerSchema(2)) == "Some changes come from a newer Margin. Update Margin to sync them.")
    #expect(text(SyncError.badRecord("x")) == "A synced change is damaged and couldn't be read.")
    #expect(text(AIError.disabled) == "AI is turned off. You can turn it on in Settings.")
    #expect(text(AIError.cloudNotAllowed) == "Cloud AI isn't allowed on this device.")
    #expect(text(AIError.noContext)
        == "There's no text here to read yet. Handwriting is read a few seconds after you write.")
    #expect(text(AIError.noValidCitations)
        == "The answer didn't point back to your notes, so it isn't shown. Try asking another way.")
    #expect(text(BackupStore.BackupError.noDocuments) == "There are no notebooks to back up.")
    #expect(text(BackupStore.BackupError.notADirectory) == "Backups need a folder. Choose another place.")
}

@Test func appErrorText() {
    #expect(text(AppError.textNotSaved(reason: nil)) == "Your text couldn't be saved. Try again.")
    #expect(text(AppError.textNotSaved(reason: "The disk is full.")) == "The disk is full.")
    #expect(text(AppError.recordingNotSaved(reason: "The recording couldn't be saved."))
        == "The recording couldn't be saved.")
}
