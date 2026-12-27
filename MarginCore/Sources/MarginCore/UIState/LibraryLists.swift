import Foundation

/// Which notebooks a library page lists.
public enum LibraryScope: Hashable, Sendable {
    case all, trash, favorites, recents
    /// nil = notebooks in no live folder.
    case folder(Folder.ID?)
}

/// The sorted lists a library window shows. A view reads them several times per update, so each is sorted once and
/// kept until something it depends on changes: the library (`LibraryStore.listRevision`), the sort setting, or the
/// language that orders names. One per window; the scope is part of the lookup, so each location has its own list.
@MainActor
public final class LibraryLists {
    private struct Basis: Equatable {
        let store: ObjectIdentifier
        let revision: LibraryStore.ListRevision
        let sort: LibrarySort
        let newestFirst: Bool
        let locale: String
    }

    /// Kept, so its `ObjectIdentifier` can't be reused by another library.
    private var store: LibraryStore?
    private var basis: Basis?
    private var notebooks: [LibraryScope: [NotebookSummary]] = [:]
    private var folders: [Folder.ID?: [Folder]] = [:]
    /// Lists built so far, for tests.
    private(set) var sorts = 0

    public init() {}

    public func notebooks(_ scope: LibraryScope, in store: LibraryStore, sort: LibrarySort, newestFirst: Bool,
                          locale: Locale = .current) -> [NotebookSummary] {
        check(store, sort, newestFirst, locale)
        if let kept = notebooks[scope] { return kept }
        let source: [NotebookSummary] = switch scope {
        case .all, .recents: store.notebooks
        case .trash: store.trashedNotebooks
        case .favorites: store.notebooks.filter(\.isFavorite)
        case .folder(let id): store.notebooks(inFolder: id)
        }
        let list: [NotebookSummary]
        if scope == .recents {
            // Last opened first, whatever the sort setting.
            list = Array(source.sorted { ($0.lastOpenedAt ?? $0.modifiedAt) > ($1.lastOpenedAt ?? $1.modifiedAt) }.prefix(50))
        } else {
            list = LibraryOrdering.sorted(source, sort: sort, reversed: !newestFirst, key: LibrarySortKey.init(notebook:))
        }
        sorts += 1
        notebooks[scope] = list
        return list
    }

    /// The live folders directly in `parent` (nil = top level).
    public func folders(in parent: Folder.ID?, of store: LibraryStore, sort: LibrarySort, newestFirst: Bool,
                        locale: Locale = .current) -> [Folder] {
        check(store, sort, newestFirst, locale)
        if let kept = folders[parent] { return kept }
        let list = LibraryOrdering.sorted(store.childFolders(of: parent), sort: sort, reversed: !newestFirst,
                                          key: LibrarySortKey.init(folder:))
        sorts += 1
        folders[parent] = list
        return list
    }

    /// Drops every list when one of the things they depend on changed. Reading the revision on every call, also when
    /// the list is kept, is what makes SwiftUI update the view on the next change.
    private func check(_ store: LibraryStore, _ sort: LibrarySort, _ newestFirst: Bool, _ locale: Locale) {
        let now = Basis(store: ObjectIdentifier(store), revision: store.listRevision, sort: sort, newestFirst: newestFirst,
                        locale: "\(locale.identifier) \(locale.collation.identifier)")
        guard now != basis else { return }
        self.store = store
        basis = now
        notebooks = [:]
        folders = [:]
    }
}
