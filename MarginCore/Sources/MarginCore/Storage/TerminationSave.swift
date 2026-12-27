import Foundation

extension LibraryStore {
    /// The app is about to end, and this is the last chance to save. Synchronous on purpose: the system ends the app
    /// when the caller returns, and blocking the main thread on an async save would deadlock, since that save needs
    /// the main thread to finish.
    ///
    /// Open text first (`drafts`), then every document, then `recordings`: finishing a long one can use up the time
    /// that is left. Every step runs even when an earlier one fails. Then the first error is thrown.
    public func saveBeforeTermination(drafts: [() throws -> Void], recordings: [() throws -> Void]) throws {
        var firstError: (any Error)?
        func attempt(_ step: () throws -> Void) {
            do { try step() } catch { firstError = firstError ?? error }
        }
        for draft in drafts { attempt(draft) }
        attempt { try saveAll() }
        for recording in recordings { attempt(recording) }
        if let firstError { throw firstError }
    }
}
