import Foundation

/// A page of the library: what the main area shows when no notebook is open. A folder, tag or smart folder that was
/// deleted (here or on another device) keeps its route; the library then shows Home's content (see `title(in:home:)`).
public enum LibraryRoute: Hashable, Sendable {
    case home, recents, favorites, trash
    case folder(Folder.ID)
    case tag(Tag.ID)
    case smart(SmartFolder.ID)

    /// The stored form: "documents", "recents", "favorites", "trash", "tag:<id>", "smart:<id>" or a bare folder id.
    /// Don't change these strings.
    public var rawValue: String {
        switch self {
        case .home: "documents"
        case .recents: "recents"
        case .favorites: "favorites"
        case .trash: "trash"
        case .folder(let id): id.uuidString
        case .tag(let id): "tag:\(id.uuidString)"
        case .smart(let id): "smart:\(id.uuidString)"
        }
    }

    /// nil for a string that names no page. An id is not checked against the library.
    public init?(rawValue: String) {
        func id(after prefix: String) -> UUID? {
            rawValue.hasPrefix(prefix) ? UUID(uuidString: String(rawValue.dropFirst(prefix.count))) : nil
        }
        switch rawValue {
        case "documents": self = .home
        case "recents": self = .recents
        case "favorites": self = .favorites
        case "trash": self = .trash
        default:
            if let id = id(after: "tag:") { self = .tag(id) }
            else if let id = id(after: "smart:") { self = .smart(id) }
            else if let id = UUID(uuidString: rawValue) { self = .folder(id) }
            else { return nil }
        }
    }

    public var folderID: Folder.ID? {
        if case .folder(let id) = self { id } else { nil }
    }

    /// Recents, Favorites and Recently Deleted: one flat list from the whole library, without folders.
    public var isCollection: Bool {
        switch self {
        case .recents, .favorites, .trash: true
        case .home, .folder, .tag, .smart: false
        }
    }

    /// The notebooks `LibraryLists` returns for this page. A tag's and a smart folder's page lists its matches itself
    /// (`LibraryQuery`), so here they have Home's list, which also shows once they are deleted.
    public var scope: LibraryScope {
        switch self {
        case .recents: .recents
        case .favorites: .favorites
        case .trash: .trash
        case .folder(let id): .folder(id)
        case .home, .tag, .smart: .folder(nil)
        }
    }

    /// SF Symbol name. A folder can have its own (`Folder.symbol`).
    public var symbol: String {
        switch self {
        case .home: "house"
        case .recents: "clock"
        case .favorites: "star"
        case .trash: "trash"
        case .folder: "folder"
        case .tag: "tag"
        case .smart: "folder.badge.gearshape"
        }
    }

    /// The page's name. `home` is what Home is called where the title shows (iPhone says "Documents"); a folder, tag
    /// or smart folder that is gone has that name too.
    @MainActor public func title(in library: LibraryStore, home: String = "Home") -> String {
        switch self {
        case .home: home
        case .recents: "Recents"
        case .favorites: "Favorites"
        case .trash: "Recently Deleted"
        case .folder(let id): library.folder(for: id)?.name ?? home
        case .tag(let id): library.tags.first { $0.id == id }?.name ?? home
        case .smart(let id): library.smartFolders.first { $0.id == id }?.name ?? home
        }
    }
}
