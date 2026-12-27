import Foundation
import Observation
import Testing
@testable import MarginCore

/// `LibraryLists` keeps sorted lists. A stale one is worse than a slow one, so most of this is about what drops them.
@MainActor
@Suite struct LibraryListsTests {
    static let scopes: [LibraryScope] = [.all, .trash, .favorites, .recents, .folder(nil)]

    static func library(_ root: URL, titles: [String] = ["Beta", "Alpha", "Gamma"]) throws -> (store: LibraryStore, ids: [UUID]) {
        let store = try freshStore(root)
        return (store, try titles.map { try store.createNotebook(title: $0, coverColor: .black).id })
    }

    @Test func readingAgainDoesNotSortAgain() throws {
        let root = testTempURL("LibraryLists")
        let (store, _) = try Self.library(root), lists = LibraryLists()
        let folder = try store.createFolder(name: "Math")
        for _ in 0..<5 {
            #expect(lists.notebooks(.all, in: store, sort: .name, newestFirst: true).map(\.title) == ["Alpha", "Beta", "Gamma"])
            #expect(lists.notebooks(.folder(folder.id), in: store, sort: .name, newestFirst: true).isEmpty)
            #expect(lists.folders(in: nil, of: store, sort: .name, newestFirst: true).map(\.name) == ["Math"])
        }
        #expect(lists.sorts == 3, "one per location and kind, also for an empty list")
        // Tags and smart folders are in no list's order or rows.
        _ = try store.createTag(name: "Exam")
        _ = lists.notebooks(.all, in: store, sort: .name, newestFirst: true)
        #expect(lists.sorts == 3)
    }

    @Test func theSortSettingAndTheLanguageDropTheLists() throws {
        let root = testTempURL("LibraryLists")
        let (store, _) = try Self.library(root), lists = LibraryLists()
        func titles(_ sort: LibrarySort, _ newestFirst: Bool, _ locale: String = "en_US") -> [String] {
            lists.notebooks(.all, in: store, sort: sort, newestFirst: newestFirst, locale: Locale(identifier: locale)).map(\.title)
        }
        #expect(titles(.name, true) == ["Alpha", "Beta", "Gamma"])
        #expect(titles(.name, false) == ["Gamma", "Beta", "Alpha"])
        #expect(titles(.created, true) == ["Gamma", "Alpha", "Beta"])
        #expect(lists.sorts == 3)
        _ = titles(.created, true)
        #expect(lists.sorts == 3)
        // The order itself comes from the system's current language; a change must sort again.
        _ = titles(.created, true, "sv_SE")
        #expect(lists.sorts == 4)
        _ = titles(.created, true, "de_DE@collation=phonebook")
        #expect(lists.sorts == 5)
    }

    /// After every kind of change, the kept lists equal lists built from nothing.
    @Test func everyLibraryChangeDropsTheLists() async throws {
        let root = testTempURL("LibraryLists")
        let (store, ids) = try Self.library(root)
        let math = try store.createFolder(name: "Math"), physics = try store.createFolder(name: "Physics")
        let doc = try store.openNotebook(ids[0], touch: false)
        // One set of lists per sort, so each is warm when the change comes.
        let warm = Dictionary(uniqueKeysWithValues: [LibrarySort.modified, .name].map { ($0, LibraryLists()) })
        func rows(_ lists: LibraryLists, _ sort: LibrarySort) -> [[NotebookSummary]] {
            (Self.scopes + [.folder(math.id), .folder(physics.id)]).map { lists.notebooks($0, in: store, sort: sort, newestFirst: true) }
        }
        func folders(_ lists: LibraryLists, _ sort: LibrarySort) -> [[Folder]] {
            [nil, math.id, physics.id].map { lists.folders(in: $0, of: store, sort: sort, newestFirst: true) }
        }
        func expectFresh(_ change: String) {
            for (sort, lists) in warm {
                #expect(rows(lists, sort) == rows(LibraryLists(), sort), "\(change), by \(sort)")
                #expect(folders(lists, sort) == folders(LibraryLists(), sort), "\(change), by \(sort)")
            }
        }
        func byName(_ scope: LibraryScope) -> [String] { warm[.name]!.notebooks(scope, in: store, sort: .name, newestFirst: true).map(\.title) }
        expectFresh("before")

        try store.renameNotebook(ids[1], to: "Zeta")
        expectFresh("rename")
        #expect(byName(.all) == ["Beta", "Gamma", "Zeta"])
        try store.moveNotebook(ids[2], toFolders: [math.id])
        expectFresh("move")
        #expect(byName(.folder(math.id)) == ["Gamma"] && byName(.folder(nil)) == ["Beta", "Zeta"])
        try store.setFavorite(ids[2], true)
        expectFresh("favorite")
        #expect(byName(.favorites) == ["Gamma"])

        // An autosave while sorted by date: the edited notebook moves to the top.
        #expect(warm[.modified]!.notebooks(.all, in: store, sort: .modified, newestFirst: true).first?.id != ids[0])
        try doc.apply(.add([typedText("new")]), to: doc.notebook.pages[0].id)
        try await doc.saveInBackground()
        expectFresh("edit")
        #expect(warm[.modified]!.notebooks(.all, in: store, sort: .modified, newestFirst: true).first?.id == ids[0])

        // Opening changes only `lastOpenedAt`: `contentVersion` stays, Recents doesn't.
        let version = store.contentVersion
        _ = try store.openNotebook(ids[1])
        #expect(store.contentVersion == version)
        expectFresh("open")
        #expect(warm[.name]!.notebooks(.recents, in: store, sort: .name, newestFirst: true).first?.id == ids[1])

        try store.trashNotebook(ids[1])
        expectFresh("trash")
        #expect(byName(.trash) == ["Zeta"] && byName(.all) == ["Beta", "Gamma"])
        try store.restoreNotebook(ids[1])
        expectFresh("restore")
        #expect(byName(.trash).isEmpty)

        try store.renameFolder(math.id, to: "Zoology")
        expectFresh("rename folder")
        #expect(warm[.name]!.folders(in: nil, of: store, sort: .name, newestFirst: true).map(\.name) == ["Physics", "Zoology"])
        try store.moveFolder(math.id, into: physics.id)
        expectFresh("move folder")
        #expect(warm[.name]!.folders(in: physics.id, of: store, sort: .name, newestFirst: true).map(\.name) == ["Zoology"])
        try store.deleteFolder(math.id)
        expectFresh("delete folder")
        #expect(byName(.folder(nil)) == ["Beta", "Gamma", "Zeta"])

        try store.load()
        expectFresh("reload")
        #expect(byName(.all) == ["Beta", "Gamma", "Zeta"])
    }

    @Test func aSyncMergeDropsTheLists() async throws {
        let a = try freshStore(), b = try freshStore(), lists = LibraryLists()
        func titles() -> [String] { lists.notebooks(.all, in: b, sort: .name, newestFirst: true).map(\.title) }
        func merge() async { _ = await b.applyIncoming(a.outgoingRecords(for: a.allSyncKeys()).values.compactMap { $0 }) }
        #expect(titles().isEmpty)
        let id = try a.createNotebook(title: "From A", coverColor: .black).id
        _ = try a.createFolder(name: "Folder A")
        await merge()
        #expect(titles() == ["From A"])
        #expect(lists.folders(in: nil, of: b, sort: .name, newestFirst: true).map(\.name) == ["Folder A"])
        try a.renameNotebook(id, to: "Renamed on A")
        await merge()
        #expect(titles() == ["Renamed on A"])
    }

    /// A view that only got a kept list must still be told about the next change.
    @Test func aKeptListIsStillObserved() throws {
        let root = testTempURL("LibraryLists")
        let (store, ids) = try Self.library(root), lists = LibraryLists()
        let changes = Counter()
        func observe(_ read: () -> Void) { withObservationTracking(read) { changes.add() } }
        func notebooks() { _ = lists.notebooks(.recents, in: store, sort: .name, newestFirst: true) }
        func folders() { _ = lists.folders(in: nil, of: store, sort: .name, newestFirst: true) }
        notebooks(); folders()

        observe(notebooks)
        _ = try store.openNotebook(ids[0])
        #expect(changes.value == 1)
        notebooks(); folders()
        observe(folders)
        _ = try store.createFolder(name: "New")
        #expect(changes.value == 2)
    }

    @Test func anotherLibraryNeverSeesTheFirstOnesLists() throws {
        let roots = [testTempURL("LibraryLists"), testTempURL("LibraryLists")], lists = LibraryLists()
        for (root, title) in zip(roots, ["One", "Two"]) {
            let store = try Self.library(root, titles: [title]).store
            #expect(lists.notebooks(.all, in: store, sort: .name, newestFirst: true).map(\.title) == [title])
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }
}
