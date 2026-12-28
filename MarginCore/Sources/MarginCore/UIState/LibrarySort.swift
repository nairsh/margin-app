import Foundation

/// How the library orders folders and documents (stored as `MarginLibrarySort`): the iPad sort menu, Home, the Mac
/// library header and the Mac folder list columns all share these rules (`LibraryOrdering`).
public enum LibrarySort: String, CaseIterable, Sendable {
    case modified, created, name, kind, pages

    /// A stored value; anything unknown falls back to date modified.
    public init(stored: String) { self = LibrarySort(rawValue: stored) ?? .modified }

    /// The sort menu's title ("Date Modified", "Date Created", "Name", …).
    public var title: String {
        switch self {
        case .modified: "Date Modified"
        case .created: "Date Created"
        case .name: "Name"
        case .kind: "Kind"
        case .pages: "Pages"
        }
    }

    /// Order of the choices in the sort menu.
    public static let menuOrder: [LibrarySort] = [.modified, .created, .name]
}

/// The values the library sorts by, read from a folder or a document summary.
public struct LibrarySortKey {
    let isFolder: Bool
    let title: String
    let isPDF: Bool
    let pages: Int
    let modified: Date
    let created: Date
}

public extension LibrarySortKey {
    init(folder: Folder) {
        self.init(isFolder: true, title: folder.name, isPDF: false, pages: 0,
                  modified: folder.modifiedAt ?? folder.createdAt, created: folder.createdAt)
    }

    init(notebook: NotebookSummary) {
        self.init(isFolder: false, title: notebook.title, isPDF: notebook.hasPDF, pages: notebook.pageCount,
                  modified: notebook.modifiedAt, created: notebook.createdAt)
    }
}

/// The one ordering rule of the library (iPad sort menu, Home, the Mac sort menu and the folder list columns).
///
/// Each column has a natural direction: dates newest first, pages most first, names A–Z (Finder order,
/// `localizedStandardCompare`, so "Math 2" comes before "Math 10"), kind "Notebook" before "PDF" then the name.
/// `reversed` flips the column only: folders always come before documents (the Mac folder list, `140:15832`).
/// Equal values keep the input order.
public enum LibraryOrdering {
    public static func sorted<Item>(_ items: [Item], sort: LibrarySort, reversed: Bool, key: (Item) -> LibrarySortKey) -> [Item] {
        items.map { (item: $0, key: key($0)) }.sorted { a, b in
            if a.key.isFolder != b.key.isFolder { return a.key.isFolder }
            let order = natural(a.key, b.key, sort: sort)
            return order == (reversed ? .orderedDescending : .orderedAscending)
        }.map(\.item)
    }

    /// The column's natural order, for two folders or two documents.
    private static func natural(_ a: LibrarySortKey, _ b: LibrarySortKey, sort: LibrarySort) -> ComparisonResult {
        // Asked for only where it counts: comparing titles is slow, and this runs for every pair of a big library.
        var byName: ComparisonResult { a.title.localizedStandardCompare(b.title) }
        switch sort {
        case .modified: return b.modified.compare(a.modified)
        case .created: return b.created.compare(a.created)
        case .name: return byName
        // Folders have no kind or page count in the list ("Folder", "—"): those columns order them by name.
        case .pages where a.isFolder: return byName
        case .pages: return a.pages == b.pages ? .orderedSame : a.pages > b.pages ? .orderedAscending : .orderedDescending
        case .kind: return a.isPDF == b.isPDF ? byName : a.isPDF ? .orderedDescending : .orderedAscending
        }
    }
}
