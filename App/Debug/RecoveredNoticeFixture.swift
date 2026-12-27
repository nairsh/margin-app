#if DEBUG
import Foundation
import MarginCore

/// The recovered-copy banner without CloudKit (the unsigned build has no iCloud container): makes notebooks, keeps
/// each in a "<title> (Recovered)" copy, deletes the original forever, and feeds the result through the same
/// `SharedLibrary.handleIncoming` sync uses. Never enabled in a user's library.
@MainActor enum RecoveredNoticeFixture {
    static var enabled: Bool { TestHooks.current.recoveredNotice && !TestHooks.current.resume }
    static let titles: [String] = ["Field Notes", "Lab Notes", "Reading List"]

    static func seed(shared: SharedLibrary) throws {
        guard enabled else { return }
        let library: LibraryStore = shared.library
        let count: Int = min(max(1, TestHooks.current.recoveredNoticeCount), titles.count)
        var result = IncomingResult()
        for title in titles.prefix(count) {
            let original: NotebookSummary = try library.createNotebook(title: title, paper: .lined, coverColor: .inkBlue)
            let copy: NotebookSummary = try library.duplicateNotebook(original.id, title: title + " (Recovered)", recovering: true)
            try library.purgeNotebook(original.id)
            result.purged.insert(original.id)
            result.recovered[original.id] = copy.id
        }
        shared.handleIncoming(result)
    }
}
#endif
