import Foundation

/// Files from a picker or a drop: readable only while access is granted. Never write back to the source.
enum PickedFile {
    static func withAccess<T>(to url: URL, isolation: isolated (any Actor)? = #isolation,
                              _ body: () async throws -> T) async rethrows -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try await body()
    }

    /// On iPad, Mail and other apps hand over a copy in the app's own Inbox folder, which nothing else empties. The
    /// user's own file, opened in place, is never touched. Not on the Mac: there `Documents/Inbox` is the user's folder.
    static func discardInboxCopy(_ url: URL) {
        if isInboxCopy(url) { try? FileManager.default.removeItem(at: url) }
    }

    static func isInboxCopy(_ url: URL) -> Bool {
        #if os(iOS)
        let inbox = URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory).resolvingSymlinksInPath().path + "/"
        return url.resolvingSymlinksInPath().path.hasPrefix(inbox)
        #else
        return false
        #endif
    }

    static func read(_ url: URL) async throws -> Data {
        try await withAccess(to: url) {
            // Not memory-mapped: the source (e.g. iCloud Drive) can change or be evicted after access ends,
            // and touching a mapped page of a truncated file crashes the app.
            try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
        }
    }
}
