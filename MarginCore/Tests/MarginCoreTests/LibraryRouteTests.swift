import Foundation
import Testing
@testable import MarginCore

@MainActor
@Suite struct LibraryRouteTests {
    static let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
    /// Every kind of page with the string that stood for it before the type existed.
    static let stored: [(route: LibraryRoute, raw: String)] = [
        (.home, "documents"), (.recents, "recents"), (.favorites, "favorites"), (.trash, "trash"),
        (.folder(id), "6F9619FF-8B86-D011-B42D-00C04FC964FF"),
        (.tag(id), "tag:6F9619FF-8B86-D011-B42D-00C04FC964FF"),
        (.smart(id), "smart:6F9619FF-8B86-D011-B42D-00C04FC964FF"),
    ]

    @Test func storedStringsRoundTrip() {
        for (route, raw) in Self.stored {
            #expect(route.rawValue == raw)
            #expect(LibraryRoute(rawValue: raw) == route)
        }
        #expect(Set(Self.stored.map(\.route)).count == Self.stored.count, "the same id as a folder, a tag and a smart folder is three pages")
    }

    @Test func otherStringsNameNoPage() {
        for raw in ["", "home", "Documents", "favourites", "tag:", "smart:", "tag:Exam", "smart:documents", "folder:\(Self.id)",
                    "tag:tag:\(Self.id)", " \(Self.id)", "\(Self.id) "] {
            #expect(LibraryRoute(rawValue: raw) == nil, "\(raw)")
        }
    }

    @Test func collectionsFoldersAndSymbols() {
        #expect(Self.stored.map(\.route).filter(\.isCollection) == [.recents, .favorites, .trash])
        #expect(Self.stored.map(\.route.folderID) == [nil, nil, nil, nil, Self.id, nil, nil])
        #expect(Self.stored.map(\.route.symbol) == ["house", "clock", "star", "trash", "folder", "tag", "folder.badge.gearshape"])
    }

    @Test func titles() throws {
        let store = try freshStore()
        let folder = try store.createFolder(name: "Math"), tag = try store.createTag(name: "Exam")
        let smart = try store.createSmartFolder(name: "Due", query: LibraryQuery(rules: [.tagsAny([tag.id])]))
        func titles(_ routes: [LibraryRoute]) -> [String] { routes.map { $0.title(in: store) } }

        #expect(titles([.home, .recents, .favorites, .trash]) == ["Home", "Recents", "Favorites", "Recently Deleted"])
        #expect(LibraryRoute.home.title(in: store, home: "Documents") == "Documents")
        let own: [LibraryRoute] = [.folder(folder.id), .tag(tag.id), .smart(smart.id)]
        #expect(titles(own) == ["Math", "Exam", "Due"])
        // An id is only looked up among its own kind.
        #expect(titles([.folder(tag.id), .tag(smart.id), .smart(folder.id)]) == ["Home", "Home", "Home"])

        try store.renameFolder(folder.id, to: "Physics")
        #expect(titles(own) == ["Physics", "Exam", "Due"])
        try store.deleteFolder(folder.id)
        try store.deleteTag(tag.id)
        try store.deleteSmartFolder(smart.id)
        #expect(titles(own) == ["Home", "Home", "Home"])
        #expect(own.map { $0.title(in: store, home: "Documents") } == ["Documents", "Documents", "Documents"])
    }

    @Test func folderPathAndTree() throws {
        let root = testTempURL("LibraryRoute")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try store.load()
        let uni = try store.createFolder(name: "University"), art = try store.createFolder(name: "Art")
        let term2 = try store.createFolder(name: "Term 2", parent: uni.id), term10 = try store.createFolder(name: "Term 10", parent: uni.id)
        let math = try store.createFolder(name: "Math", parent: term2.id)

        #expect(store.folderPath(to: math.id).map(\.name) == ["University", "Term 2", "Math"])
        #expect(store.folderPath(to: nil).isEmpty)
        #expect(store.folderPath(to: UUID()).isEmpty)
        #expect(store.folderPathText(to: math.id) == "University › Term 2 › Math")
        #expect(store.folderPathText(to: nil) == nil)
        #expect(store.primaryFolder(in: [term10.id, term2.id, uni.id])?.id == term2.id, "2 before 10")
        #expect(store.primaryFolder(in: [UUID()]) == nil)
        #expect(store.childFoldersByName(of: uni.id).map(\.id) == [term2.id, term10.id], "2 before 10, as people count")
        #expect(store.folderTree().map(\.folder.id) == [art.id, uni.id, term2.id, math.id, term10.id])
        #expect(store.folderTree().map(\.depth) == [0, 0, 1, 2, 1])
        #expect(store.folderTree { $0.id == uni.id }.map(\.folder.id) == [art.id, uni.id, term2.id, term10.id], "Term 2 is closed")
    }

    @Test func contentsAndOrder() throws {
        let root = testTempURL("LibraryRoute")
        let store = LibraryStore(rootURL: root), lists = LibraryLists()
        try store.load()
        func names(_ route: LibraryRoute, _ sort: LibrarySort = .name, newestFirst: Bool = true) -> [String] {
            lists.notebooks(route.scope, in: store, sort: sort, newestFirst: newestFirst).map(\.title)
        }
        for (route, raw) in Self.stored { #expect(names(route).isEmpty, "\(raw) in an empty library") }

        let folder = try store.createFolder(name: "Math"), tag = try store.createTag(name: "Exam")
        func add(_ title: String, in folder: Folder.ID? = nil) throws -> UUID {
            try store.createNotebook(title: title, coverColor: .black, folderID: folder).id
        }
        let beta = try add("Beta"), alpha = try add("Alpha")
        let sets = try add("Sets", in: folder.id), limits = try add("Limits", in: folder.id), gone = try add("Gone", in: folder.id)
        for id in [beta, sets, gone] { try store.setFavorite(id, true) }
        try store.trashNotebook(gone)

        #expect(names(.home) == ["Alpha", "Beta"], "only notebooks in no folder")
        #expect(names(.folder(folder.id)) == ["Limits", "Sets"], "not the deleted one")
        #expect(names(.favorites) == ["Beta", "Sets"], "from every folder, not the deleted one")
        #expect(names(.trash) == ["Gone"])
        #expect(names(.tag(tag.id)) == names(.home) && names(.smart(Self.id)) == names(.home))
        #expect(names(.folder(Self.id)).isEmpty, "a folder that never existed")

        for route in [LibraryRoute.home, .folder(folder.id), .favorites] {
            #expect(names(route, newestFirst: false) == names(route).reversed())
        }
        #expect(names(.home, .created) == ["Alpha", "Beta"] && names(.home, .created, newestFirst: false) == ["Beta", "Alpha"])
        // Recents ignores the sort setting: last opened first.
        for id in [limits, beta, alpha, sets] { _ = try store.openNotebook(id) }
        for sort in LibrarySort.allCases { #expect(names(.recents, sort) == ["Sets", "Alpha", "Beta", "Limits"], "\(sort)") }

        try store.deleteFolder(folder.id)
        #expect(names(.folder(folder.id)).isEmpty)
        #expect(names(.home) == ["Alpha", "Beta", "Limits", "Sets"])
    }
}
