import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Copying and moving pages into another notebook (THE-139).

@MainActor private func ink(_ doc: NotebookDocument, _ page: PageInfo) throws -> [[StrokePoint]] {
    try doc.content(for: page.id).elements.compactMap { if case .stroke(let s) = $0 { s.points } else { nil } }
}

@Test @MainActor func copiedPagesComeWithEverythingOnThem() async throws {
    let store = try freshStore()
    let from = try store.inkedNotebook("From", pages: 3), to = try store.inkedNotebook("To", pages: 1)
    let o = from.notebook.pages.map(\.id)
    let picture = try from.addAsset(Data("picture".utf8), kind: .image)
    try from.apply(.add([.image(ImageElement(frame: CGRect(x: 0, y: 0, width: 9, height: 9), assetID: picture.id)), typedText("Hello")]), to: o[2])
    try from.setBookmark("Here", forPage: o[2])
    try from.setLinks([PageLink(rect: CGRect(x: 1, y: 1, width: 9, height: 9), target: LinkTarget(notebookID: from.notebook.id, pageID: o[2])),
                       PageLink(rect: CGRect(x: 1, y: 30, width: 9, height: 9), target: LinkTarget(notebookID: from.notebook.id, pageID: o[1]))], forPage: o[0])
    var steps: [Int] = []
    let copies = try await from.sendPages([o[2], o[0]], to: to, moving: false) { done, _ in steps.append(done) }

    #expect(steps == [1, 2])
    #expect(from.notebook.pages.map(\.id) == o)
    #expect(to.notebook.pages.dropFirst().map(\.id) == copies.map(\.id), "at the end, in page order")
    #expect(try ink(to, copies[0]) == ink(from, from.notebook.pages[0]))
    let old = try from.content(for: o[2]).elements, new = try to.content(for: copies[1].id).elements
    #expect(new.count == 3 && Set(new.map(\.id)).isDisjoint(with: old.map(\.id)))
    #expect(try Data(contentsOf: to.assetURL(picture.id)) == Data("picture".utf8))
    #expect(to.notebook.pages[2].bookmark == "Here")
    let targets = Set(to.notebook.pages[1].links.map(\.target))
    #expect(targets == [LinkTarget(notebookID: to.notebook.id, pageID: copies[1].id), LinkTarget(notebookID: from.notebook.id, pageID: o[1])],
            "a link between the copied pages goes to the copy, another one to where it went")

    try to.undo()
    #expect(to.notebook.pages.count == 1, "one undo step")
}

@Test @MainActor func movedPagesLeaveOnceTheyAreSavedInTheOther() async throws {
    let store = try freshStore()
    let from = try store.inkedNotebook("From", pages: 3), to = try store.inkedNotebook("To", pages: 1)
    let o = from.notebook.pages.map(\.id), before = try ink(from, from.notebook.pages[1])
    let copies = try await from.sendPages([o[1]], to: to, moving: true)
    #expect(from.notebook.pages.map(\.id) == [o[0], o[2]])
    #expect(from.trashedPages.map(\.id).contains(o[1]))
    #expect(!to.hasUnsavedChanges)
    #expect(try ink(to, copies[0]) == before)
    try from.undo()
    #expect(from.notebook.pages.map(\.id) == o)
    #expect(try ink(from, from.notebook.pages[1]) == before)
}

@Test @MainActor func aFailedOrImpossibleMoveChangesNothing() async throws {
    let store = try freshStore()
    let from = try store.inkedNotebook("From", pages: 2), to = try store.inkedNotebook("To", pages: 1)
    let o = from.notebook.pages.map(\.id)
    await #expect(throws: StorageError.lastPage) { try await from.sendPages(o, to: to, moving: true) }
    // A picture whose file is missing: better no copy than one without it.
    try from.apply(.add([.image(ImageElement(frame: .zero, assetID: String(repeating: "a", count: 64)))]), to: o[0])
    await #expect(throws: (any Error).self) { try await from.sendPages([o[0]], to: to, moving: true) }
    #expect(from.notebook.pages.map(\.id) == o)
    #expect(to.notebook.pages.count == 1)
    #expect(try await from.sendPages([o[0]], to: from, moving: true).isEmpty)
}

@Test @MainActor func aPageChangedWhileOthersAreReadIsSentAsItIsNow() async throws {
    let store = try freshStore()
    let from = try store.inkedNotebook("From", pages: 3), to = try store.inkedNotebook("To", pages: 1)
    let o = from.notebook.pages.map(\.id)
    var changed = false
    let copies = try await from.sendPages([o[0], o[1]], to: to, moving: true) { _, _ in
        if !changed { changed = true; try? from.type("late", on: o[0]) }
    }
    #expect(changed)
    #expect(try to.content(for: copies[0].id).elements.count == 2)
}
