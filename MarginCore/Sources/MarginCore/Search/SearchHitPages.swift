import Foundation

/// What the library reads from the notebook.json of every notebook with a hit: its pages' numbers, and which pages are
/// bookmarked. notebook.json is the truth; the index catches up a little later.
public struct SearchHitPages: Sendable {
    public private(set) var numbers: [UUID: Int] = [:]
    private var bookmarked: Set<UUID> = []

    public init() {}

    /// Reads the files of `notebooks`; one that can't be read has no pages here. Call from a worker; stops early when its
    /// task is cancelled.
    public init(rootURL: URL, notebooks: Set<UUID>) {
        for id in notebooks {
            guard !Task.isCancelled else { return }
            guard let notebook = try? Layout.readPageList(Layout.package(rootURL, id)) else { continue }
            for (index, page) in notebook.pages.enumerated() {
                numbers[page.id] = index + 1
                if page.bookmark != nil { bookmarked.insert(page.id) }
            }
        }
    }

    /// `hits` without the ones the index still has but the library doesn't: a notebook that is not in `live`, a page
    /// that is gone, or a page that lost its bookmark (just removed, or a stale row from an older build).
    public func confirmed(_ hits: [SearchHit], live: Set<UUID>) -> [SearchHit] {
        hits.filter { hit in
            guard live.contains(hit.notebookID) else { return false }
            guard let pageID = hit.pageID else { return true }
            guard numbers[pageID] != nil else { return false }
            return hit.source != .bookmark || bookmarked.contains(pageID)
        }
    }
}
