import Foundation
import Testing
@testable import MarginCore

@Suite struct LibrarySortTests {
    static let base = Date(timeIntervalSince1970: 1_800_000_000)

    static func key(_ title: String, pdf: Bool = false, pages: Int = 1, modified: TimeInterval = 0) -> LibrarySortKey {
        LibrarySortKey(isFolder: false, title: title, isPDF: pdf, pages: pages, modified: base.addingTimeInterval(modified), created: base)
    }

    static func folder(_ title: String, modified: TimeInterval = 0) -> LibrarySortKey {
        LibrarySortKey(isFolder: true, title: title, isPDF: false, pages: 0, modified: base.addingTimeInterval(modified), created: base)
    }

    static func titles(_ keys: [LibrarySortKey], _ sort: LibrarySort, reversed: Bool = false) -> [String] {
        LibraryOrdering.sorted(keys, sort: sort, reversed: reversed, key: { $0 }).map(\.title)
    }

    @Test func storedValuesFallBackToModified() {
        #expect(LibrarySort(stored: "name") == .name)
        #expect(LibrarySort(stored: "pages") == .pages)
        #expect(LibrarySort(stored: "unknown") == .modified)
        #expect(LibrarySort(stored: "") == .modified)
        #expect(LibrarySort.menuOrder == [.modified, .created, .name])
    }

    @Test func pageSortsNewestFirstByNameAscendingAndKeepsTiesInInputOrder() {
        let keys = [Self.key("Beta", modified: 10), Self.key("Alpha", modified: 30), Self.key("Gamma", modified: 30), Self.key("Delta", modified: 20)]
        #expect(Self.titles(keys, .modified) == ["Alpha", "Gamma", "Delta", "Beta"])
        #expect(Self.titles(keys, .modified, reversed: true) == ["Beta", "Delta", "Alpha", "Gamma"])
        #expect(Self.titles(keys, .name) == ["Alpha", "Beta", "Delta", "Gamma"])
        #expect(Self.titles(keys, .name, reversed: true) == ["Gamma", "Delta", "Beta", "Alpha"])
    }

    @Test func foldersAlwaysComeFirstInAMixedList() {
        let keys = [Self.key("Alpha", modified: 100), Self.folder("Zebra Folder", modified: 1), Self.key("Beta", modified: 2)]
        for sort in LibrarySort.allCases {
            for reversed in [false, true] {
                #expect(Self.titles(keys, sort, reversed: reversed).first == "Zebra Folder", "\(sort) reversed=\(reversed)")
            }
        }
        // Documents keep their own column order after the folder.
        #expect(Self.titles(keys, .modified) == ["Zebra Folder", "Alpha", "Beta"])
        #expect(Self.titles(keys, .modified, reversed: true) == ["Zebra Folder", "Beta", "Alpha"])
    }

    @Test func kindAndPagesGroupDocumentsAndOrderFoldersByName() {
        // Two folders and three documents (notebooks and PDFs) in one list.
        let keys = [Self.key("Zeta", pdf: true, pages: 2, modified: 50), Self.folder("F Beta", modified: 50),
                    Self.key("Notes", pages: 9, modified: 10), Self.folder("F Alpha", modified: 1),
                    Self.key("Algebra", pdf: true, pages: 40, modified: 5)]
        // Folders by name, then documents by kind ("Notebook" before "PDF"), each group A–Z by title.
        #expect(Self.titles(keys, .kind) == ["F Alpha", "F Beta", "Notes", "Algebra", "Zeta"])
        #expect(Self.titles(keys, .kind, reversed: true) == ["F Beta", "F Alpha", "Zeta", "Algebra", "Notes"])
        // Folders by name (they have no page count), then most pages first.
        #expect(Self.titles(keys, .pages) == ["F Alpha", "F Beta", "Algebra", "Notes", "Zeta"])
        #expect(Self.titles(keys, .pages, reversed: true) == ["F Beta", "F Alpha", "Zeta", "Notes", "Algebra"])
        #expect(Self.titles(keys, .name) == ["F Alpha", "F Beta", "Algebra", "Notes", "Zeta"])
        #expect(Self.titles(keys, .name, reversed: true) == ["F Beta", "F Alpha", "Zeta", "Notes", "Algebra"])
    }

    @Test func documentSummariesSortByEachColumn() {
        var docs = ["zeta", "Alpha", "beta"].map { NotebookSummary(Notebook(title: $0)) }
        for index in docs.indices {
            docs[index].modifiedAt = Self.base.addingTimeInterval(Double(index))
            docs[index].createdAt = Self.base.addingTimeInterval(-Double(index))
            docs[index].pageCount = index + 1
        }
        docs[1].hasPDF = true
        func order(_ sort: LibrarySort, reversed: Bool = false) -> [String] {
            LibraryOrdering.sorted(docs, sort: sort, reversed: reversed, key: LibrarySortKey.init(notebook:)).map(\.title)
        }
        #expect(order(.kind) == ["beta", "zeta", "Alpha"])
        #expect(order(.pages) == ["beta", "Alpha", "zeta"])
        #expect(order(.pages, reversed: true) == ["zeta", "Alpha", "beta"])
        #expect(order(.modified) == ["beta", "Alpha", "zeta"])
        #expect(order(.modified, reversed: true) == ["zeta", "Alpha", "beta"])
        #expect(order(.created) == ["zeta", "Alpha", "beta"])
        #expect(order(.name) == ["Alpha", "beta", "zeta"])
        #expect(order(.name, reversed: true) == ["zeta", "beta", "Alpha"])
    }

    @Test func aFolderWithoutAModifiedDateSortsByItsCreation() {
        var folder = Folder(name: "Mathematik", createdAt: Self.base)
        folder.modifiedAt = nil
        let key = LibrarySortKey(folder: folder)
        #expect(key.isFolder && key.title == "Mathematik" && key.modified == folder.createdAt)
    }

    @Test func namesSortLikeFinderAndCloseDatesStayDistinct() {
        // Finder order: numbers compare as numbers, case does not split the list.
        #expect(Self.titles(["Math 10", "math 2", "Math 1", "Biology"].map { Self.key($0) }, .name) == ["Biology", "Math 1", "math 2", "Math 10"])
        // Saves a second apart still order newest first.
        let close = [Self.key("a", modified: 0), Self.key("b", modified: 1), Self.key("c", modified: 0.5)]
        #expect(Self.titles(close, .modified) == ["b", "c", "a"])
        #expect(Self.titles(close, .modified, reversed: true) == ["a", "c", "b"])
    }

    @Test func aLargeLibrarySortsStably() {
        // 3,000 items with 10 distinct dates: each date group keeps the input order.
        let sorted = Self.titles((0..<3_000).map { Self.key("n\($0)", modified: TimeInterval($0 % 10)) }, .modified)
        #expect(sorted == (0..<10).reversed().flatMap { date in (0..<300).map { "n\($0 * 10 + date)" } })
    }
}
