import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: Bookmarks

@Test @MainActor func bookmarksListUndoAndPersist() throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, p0) = try store.newNotebook("B")
    let p1 = try doc.addPage().id
    let p2 = try doc.addPage().id
    #expect(doc.notebook.bookmarkedPages.isEmpty)

    try doc.setBookmark("Ch 2", forPage: p2)
    try doc.setBookmark("", forPage: p0)                 // bookmarked, untitled
    #expect(doc.notebook.bookmarkedPages.map(\.id) == [p0, p2])   // page order, not bookmark order
    try doc.undo()
    #expect(doc.notebook.bookmarkedPages.map(\.id) == [p2])
    try doc.redo()
    #expect(doc.notebook.bookmarkedPages.map(\.bookmark) == ["", "Ch 2"])
    try doc.setBookmark(nil, forPage: p2)
    #expect(doc.notebook.bookmarkedPages.map(\.id) == [p0])
    let unknown = UUID()
    #expect(throws: StorageError.pageNotFound(unknown)) { try doc.setBookmark("x", forPage: unknown) }

    // A trashed page leaves the list.
    try doc.setBookmark("Gone", forPage: p1)
    try doc.removePage(p1)
    #expect(doc.notebook.bookmarkedPages.map(\.id) == [p0])
    try doc.setBookmark("Back", forPage: p2)
    try doc.save()

    let reopened = try freshStore(root).openNotebook(doc.notebook.id)
    #expect(reopened.notebook.bookmarkedPages.map(\.bookmark) == ["", "Back"])
    #expect(reopened.notebook.formatVersion == Notebook.currentFormatVersion)
    try checkInvariants(reopened)
}

/// Bookmarks are stamped like tags: own register, never raise content, and only pages that need it go out at
/// record schema 3. A page that never had one encodes exactly as before (no key, no stamp).
@Test @MainActor func bookmarkWritesStampTheirOwnRegister() throws {
    let store = try freshStore()
    let doc = try store.newNotebook("S").doc
    let nb = doc.notebook.id, page = doc.notebook.pages[0].id
    func meta() -> PageMeta { doc.notebook.sync!.pages[page]! }

    #expect(meta().bookmarkS == .zero)
    #expect(!String(decoding: try JSONEncoder().encode(doc.notebook.pages[0]), as: UTF8.self).contains("bookmark"))
    #expect(!String(decoding: try JSONEncoder().encode(meta()), as: UTF8.self).contains("bookmark"))

    let content = meta().content
    store.sync.clearPending(store.sync.pending)
    try doc.setBookmark("Intro", forPage: page)
    #expect(meta().bookmarkS > .zero && meta().content == content)
    #expect(store.sync.pending == [.page(nb, page)])
    let first = meta().bookmarkS
    try doc.undo()
    #expect(meta().bookmarkS > first && doc.notebook.pages[0].bookmark == nil)

    // A new page without a bookmark is not stamped.
    let plain = try doc.addPage().id
    #expect(doc.notebook.sync!.pages[plain]!.bookmarkS == .zero)
}

@Test @MainActor func bookmarksSyncBetweenDevices() throws {
    let (sa, a, sb, b, page) = try twoDevices()
    try a.setBookmark("Ch 1", forPage: page)
    #expect(try push(sa, a, into: sb, b).isEmpty)        // no page content changed
    #expect(b.notebook.pages[0].bookmark == "Ch 1")
    try b.setBookmark("Intro", forPage: page)             // later write wins on both
    try push(sb, b, into: sa, a)
    #expect(a.notebook.pages[0].bookmark == "Intro")
    try b.setBookmark(nil, forPage: page)                 // clearing syncs too
    try push(sb, b, into: sa, a)
    #expect(a.notebook.pages[0].bookmark == nil && a.notebook.bookmarkedPages.isEmpty)
    #expect(a.notebook.sync!.pages[page]!.bookmarkS == b.notebook.sync!.pages[page]!.bookmarkS)
    try checkInvariants(a, "a")
    try checkInvariants(b, "b")
}

/// `LibraryStore.setBookmark` on a notebook that isn't open (the library's "Remove Bookmark"): the same register
/// and rules as the editor (never raises content, only the Page record goes pending), saved to disk, a no-op when
/// nothing changes or the page is gone, and it reaches another device.
@Test @MainActor func closedNotebookBookmarksPersistAndSync() throws {
    let (ra, rb) = (syncRoot(), syncRoot())
    let sa = try freshStore(ra)
    let summary = try sa.createNotebook(title: "Closed", coverColor: .black)
    let id = summary.id
    let page = try #require(summary.firstPageID)
    try copyPackage(id, from: ra, to: rb)
    func saved() throws -> Notebook { try Layout.readNotebook(Layout.package(ra, id)) }
    func meta() throws -> PageMeta { try #require(try saved().sync?.pages[page]) }
    let content = try meta().content
    sa.sync.clearPending(sa.sync.pending)

    try sa.setBookmark(notebookID: id, pageID: page, "Ch 1")
    var m = try meta()
    let first = m.bookmarkS
    #expect(first > .zero && m.content == content)
    #expect(try saved().pages[0].bookmark == "Ch 1")
    #expect(sa.sync.pending == [.page(id, page)])

    // Unchanged, or a page that is gone: nothing is stamped or queued.
    sa.sync.clearPending(sa.sync.pending)
    try sa.setBookmark(notebookID: id, pageID: page, "Ch 1")
    try sa.setBookmark(notebookID: id, pageID: UUID(), "Elsewhere")
    #expect(sa.sync.pending.isEmpty)
    m = try meta()
    #expect(m.bookmarkS == first)

    // Clearing and setting again each stamp the register again; content never moves.
    try sa.setBookmark(notebookID: id, pageID: page, nil)
    m = try meta()
    let cleared = m.bookmarkS
    #expect(cleared > first)
    #expect(try saved().pages[0].bookmark == nil)
    try sa.setBookmark(notebookID: id, pageID: page, "Introduction")
    m = try meta()
    #expect(m.bookmarkS > cleared && m.content == content)
    #expect(sa.sync.pending == [.page(id, page)])

    // Opening reads the saved file; the pending Page record carries the bookmark to a device that never saw it.
    let a = try sa.openNotebook(id)
    #expect(a.notebook.pages[0].bookmark == "Introduction")
    #expect(a.notebook.formatVersion == Notebook.currentFormatVersion)
    let sb = try freshStore(rb)
    let b = try sb.openNotebook(id)
    #expect(b.notebook.pages[0].bookmark == nil)
    #expect(try push(sa, a, into: sb, b).isEmpty)        // no page content changed
    #expect(b.notebook.pages[0].bookmark == "Introduction")
    #expect(b.notebook.sync!.pages[page]!.bookmarkS == a.notebook.sync!.pages[page]!.bookmarkS)
    try checkInvariants(a, "a")
    try checkInvariants(b, "b")
}

/// The closed path on a trashed page (a stale library search result's "Remove Bookmark"): the bookmark changes on
/// the trashed copy, only its own register is stamped, and the page stays trashed.
@Test @MainActor func closedBookmarkOnATrashedPageNeverRevivesIt() throws {
    let root = syncRoot()
    var store = try freshStore(root)
    let id = try store.createNotebook(title: "Trash", coverColor: .black).id
    let page: UUID
    do {
        let doc = try store.openNotebook(id)
        page = try doc.addPage().id
        try doc.setBookmark("Ch 2", forPage: page)
        try doc.removePage(page)
        try doc.save()
    }
    store = try freshStore(root)   // a relaunch: this store may keep the document until its undo steps are written
    #expect(store.openDocument(id) == nil, "the closed path, not the open document")
    func saved() throws -> Notebook { try Layout.readNotebook(Layout.package(root, id)) }
    let before: PageMeta = try #require(try saved().sync?.pages[page])
    #expect(!before.isLive)

    try store.setBookmark(notebookID: id, pageID: page, "Renamed")
    var n: Notebook = try saved()
    var m: PageMeta = try #require(n.sync?.pages[page])
    #expect(n.sync?.trashedPages.first { $0.id == page }?.bookmark == "Renamed")
    #expect(!n.pages.contains { $0.id == page })
    #expect(!m.isLive && m.content == before.content && m.trs == before.trs)
    #expect(m.bookmarkS > before.bookmarkS)

    try store.setBookmark(notebookID: id, pageID: page, nil)
    n = try saved()
    m = try #require(n.sync?.pages[page])
    #expect(n.sync?.trashedPages.first { $0.id == page }?.bookmark == nil)
    #expect(!n.pages.contains { $0.id == page })
    #expect(!m.isLive && m.content == before.content)

    let reopened = try store.openNotebook(id)
    #expect(!reopened.notebook.pages.contains { $0.id == page })
    #expect(reopened.notebook.bookmarkedPages.isEmpty)
    try checkInvariants(reopened)
}
