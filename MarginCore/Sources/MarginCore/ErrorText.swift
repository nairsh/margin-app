import Foundation

// The words people see when something fails. Without `LocalizedError`, `localizedDescription` reads
// "The operation couldn't be completed. (MarginCore.StorageError error 1.)".

extension StorageError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unsupportedFormatVersion(let found, let supported):
            found > supported ? "This was saved by a newer Margin. Update Margin to open it. Nothing was changed."
                : "This was saved in a format Margin can't read. Nothing was changed."
        case .corruptFile(let url):
            url.lastPathComponent == "library.json" ? LibraryProblem.damaged.message
                : "One of Margin's files is damaged and couldn't be read. It was left unchanged."
        case .corruptPage: "This page is damaged and couldn't be read. It was left unchanged."
        case .notebookNotFound: "This notebook couldn't be found."
        case .pageNotFound: "This page couldn't be found."
        case .notebookDeleted: "This notebook was permanently deleted."
        case .libraryNotLoaded: "Your folders and tags couldn't be loaded, so they can't be changed. This protects what's saved."
        case .folderCycle: "A folder can't be moved into itself or one of its subfolders."
        case .tagNameTaken(let name):
            // Also thrown for a blank name.
            name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Give the tag a name."
                : "A tag named “\(name)” already exists."
        case .lastPage: "A notebook needs at least one page."
        }
    }
}

extension HistoryError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .versionNotFound: "This version couldn't be found."
        case .incompleteVersion: "Parts of this version are missing. You can still restore it as a copy."
        case .historyUnavailable: "History is unavailable. Your current page is safe. Try Restore as Copy to recover this version."
        }
    }
}

extension ExportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidPageRange: "Choose pages that are in this notebook."
        case .unsupportedFormatVersion: "This file was made by a newer Margin. Update Margin, then import it again."
        case .invalidBundle: "This isn't a complete Margin file, or part of it is damaged."
        case .restrictedBundle: "A Margin file always includes every page, with its recordings, flashcards and original PDFs."
        }
    }
}

extension SyncError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .newerSchema: "Some changes come from a newer Margin. Update Margin to sync them."
        case .badRecord: "A synced change is damaged and couldn't be read."
        }
    }
}

extension AIError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .disabled: "AI is turned off. You can turn it on in Settings."
        case .cloudNotAllowed: "Cloud AI isn't allowed on this device."
        case .noContext: "There's no text here to read yet. Handwriting is read a few seconds after you write."
        case .noValidCitations: "The answer didn't point back to your notes, so it isn't shown. Try asking another way."
        }
    }
}

extension BackupStore.BackupError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .nothingReadable: "None of the notebooks could be read."
        case .noDocuments: "There are no notebooks to back up."
        case .notADirectory: "Backups need a folder. Choose another place."
        }
    }
}

/// Failures the app reports itself. `reason` is what the editor or recorder already said, when it said anything.
public enum AppError: LocalizedError, Equatable, Sendable {
    case textNotSaved(reason: String?)
    case recordingNotSaved(reason: String)

    public var errorDescription: String? {
        switch self {
        case .textNotSaved(let reason): reason ?? "Your text couldn't be saved. Try again."
        case .recordingNotSaved(let reason): reason
        }
    }
}
