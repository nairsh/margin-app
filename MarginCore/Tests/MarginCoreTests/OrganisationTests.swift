import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// M6 organisation core (ADR-010, docs/organisation.md): page tags, the tag view, smart folders, links.

private extension LibraryStore {
    /// What the tag view shows.
    func tagged(_ tag: MarginCore.Tag.ID) -> LibraryMatches { try! matches(LibraryQuery(rules: [.tagsAny([tag])])) }
}

// MARK: 1. File versions

@Test func untaggedPagesOmitTagAndLinkKeys() throws {
    let h = Stamp(millis: 5, counter: 1, replica: 9)
    for pdf in [nil, PDFPageRef(assetID: "abc", pageIndex: 2)] {
        let p = PageInfo(paper: .lined, pdfBacking: pdf, createdAt: Date(timeIntervalSinceReferenceDate: 12.5))
        let keys = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
        #expect(keys["tagIDs"] == nil && keys["links"] == nil)
    }
    for trashed in [nil, Date(timeIntervalSinceReferenceDate: 3)] {
        var m = PageMeta(order: OrderKey("a0"), stamp: h)
        m.trashedAt = trashed
        let keys = try JSONSerialization.jsonObject(with: JSONEncoder().encode(m)) as! [String: Any]
        #expect(keys["tags"] == nil && keys["links"] == nil)
    }
    // Tagged values round-trip, and tags are written sorted (Set order never reaches the bytes).
    let tags: Set<UUID> = Set((0..<8).map { _ in UUID() })
    let link = PageLink(rect: CGRect(x: 1, y: 2, width: 3, height: 4), target: LinkTarget(notebookID: UUID(), pageID: UUID(), rect: .zero))
    let p = PageInfo(tagIDs: tags, links: [link])
    #expect(try JSONDecoder().decode(PageInfo.self, from: JSONEncoder().encode(p)) == p)
    let written = (try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any])["tagIDs"] as! [String]
    #expect(written == tags.map(\.uuidString).sorted())
    var m = PageMeta(order: OrderKey("a0"), stamp: h)
    m.tags = [UUID(): Member(on: true, s: h)]
    m.links = [link.id: Member(on: false, s: h)]
    #expect(try JSONDecoder().decode(PageMeta.self, from: JSONEncoder().encode(m)) == m)
}

@Test @MainActor func olderAndNewerNotebooksAreRefused() throws {
    let root = syncRoot()
    let id = try freshStore(root).createNotebook(title: "Two", coverColor: .black).id
    let file = Layout.notebookFile(Layout.package(root, id))
    var dict = try readJSON(file)
    for version in [Notebook.currentFormatVersion - 1, Notebook.currentFormatVersion + 1] {
        dict["formatVersion"] = version
        try writeJSON(dict, to: file)
        #expect(throws: StorageError.unsupportedFormatVersion(found: version, supported: Notebook.currentFormatVersion)) {
            try Layout.readNotebook(Layout.package(root, id))
        }
    }
}

@Test @MainActor func otherLibraryVersionsAreRefusedAndOldIndexesRebuilt() throws {
    let root = syncRoot()
    let libraryURL = root.appending(path: "library.json")
    let store = try freshStore(root)
    try store.createFolder(name: "F")
    let written = try readJSON(libraryURL)
    #expect(written["version"] as? Int == 3)
    let stamps = written["sync"] as? [String: Any]
    #expect((stamps?["folders"] as? [String: Any])?.count == 1)

    // Any other library version is refused; writes stay locked.
    for version in [2, 4] {
        var other = written
        other["version"] = version
        try writeJSON(other, to: libraryURL)
        let refused = LibraryStore(rootURL: root)
        #expect(throws: StorageError.unsupportedFormatVersion(found: version, supported: 3)) { try refused.load() }
        #expect(throws: StorageError.libraryNotLoaded) { try refused.createTag(name: "X") }
    }
    try writeJSON(written, to: libraryURL)

    // An index of another version is rebuilt.
    try store.createNotebook(title: "N", coverColor: .black)
    #expect(try freshStore(root).lastLoadUsedIndex)
    try setIndexVersion(1, root)
    let rebuilt = try freshStore(root)
    #expect(!rebuilt.lastLoadUsedIndex && rebuilt.notebooks.count == 1)
}

// MARK: 2. One tag across 200 pages in 20 notebooks

@Test @MainActor func oneTagAcross200PagesOpensAsOneView() throws {
    let store = try freshStore(), root = store.rootURL
    let tag = try store.createTag(name: "Exam")
    var order: [UUID: [UUID]] = [:]
    for i in 0..<20 {
        let id = try store.createNotebook(title: "N\(i)", coverColor: .black).id
        let doc = try store.openNotebook(id)
        for _ in 0..<9 { try doc.addPage() }
        for p in doc.notebook.pages { try doc.setTags([tag.id], forPage: p.id) }
        order[id] = doc.notebook.pages.map(\.id)
    }
    let notebookTagged = Array(order.keys.prefix(3))
    for id in notebookTagged { try store.setTags(id, [tag.id]) }
    try store.saveAll()

    let fresh = try freshStore(root)
    let opened = fresh.notebooks.map(\.lastOpenedAt)
    let start = ContinuousClock.now
    let view = fresh.tagged(tag.id)
    let took = ms(ContinuousClock.now - start)
    print("[bench] tag view, 200 pages in 20 notebooks: \(String(format: "%.2f", took)) ms")
    #expect(took < 50)
    #expect(view.pages.count == 200 && !view.needsNewerApp)
    #expect(Set(view.notebooks.map(\.id)) == Set(notebookTagged))
    var seen: [UUID] = []
    for p in view.pages where seen.last != p.notebookID { seen.append(p.notebookID) }
    #expect(seen.count == 20, "pages grouped by notebook")
    for (nb, pages) in order { #expect(view.pages.filter { $0.notebookID == nb }.map(\.pageID) == pages) }
    #expect(view.pages.allSatisfy { $0.tagIDs == [tag.id] && order[$0.notebookID]?[$0.pageIndex] == $0.pageID })
    #expect(fresh.notebooks.map(\.lastOpenedAt) == opened, "the tag view opens no notebook")

    // The index is a cache: rebuilt from notebook.json, same view.
    try FileManager.default.removeItem(at: root.appending(path: "index.bin"))
    let rebuilt = try freshStore(root)
    #expect(!rebuilt.lastLoadUsedIndex)
    #expect(rebuilt.tagged(tag.id) == view)

    // A page tagged a second ago shows before any save.
    let doc = try rebuilt.openNotebook(order.keys.first!)
    let page = try doc.addPage()
    try doc.setTags([tag.id], forPage: page.id)
    #expect(doc.hasUnsavedChanges)
    #expect(rebuilt.tagged(tag.id).pages.contains { $0.pageID == page.id })
}

// MARK: 3. Links

@Test @MainActor func backlinksAndBrokenLinkStates() async throws {
    let store = try freshStore(), root = store.rootURL
    let a = try store.createNotebook(title: "A", coverColor: .black).id
    let b = try store.createNotebook(title: "B", coverColor: .black).id
    let c = try store.createNotebook(title: "C", coverColor: .black).id
    let docB = try store.openNotebook(b)
    let b2 = try docB.addPage().id
    try docB.save()
    let docA = try store.openNotebook(a)
    let a1 = docA.notebook.pages[0].id
    let toB = PageLink(rect: CGRect(x: 10, y: 20, width: 80, height: 16), target: LinkTarget(notebookID: b, pageID: b2, rect: CGRect(x: 0, y: 300, width: 100, height: 100)))
    let toC = PageLink(rect: CGRect(x: 10, y: 60, width: 80, height: 16), target: LinkTarget(notebookID: c))

    store.sync.clearPending(store.sync.pending)
    try docA.setLinks([toC, toB, toC], forPage: a1)
    #expect(docA.notebook.pages[0].links == [toB, toC].sorted { UUID.precedes($0.id, $1.id) })
    #expect(store.sync.pending.contains(.page(a, a1)))
    // Unsaved: the overlay already shows it.
    #expect(store.backlinks(to: b) == [Backlink(notebookID: a, pageID: a1, pageIndex: 0, link: toB)])
    #expect(store.backlinks(to: b, page: b2).count == 1 && store.backlinks(to: b, page: UUID()).isEmpty)
    #expect(store.backlinks(to: c).map(\.link) == [toC])
    try docA.save()

    #expect(await store.state(of: toB.target) == .ok(pageIndex: 1))
    #expect(await store.state(of: toC.target) == .ok(pageIndex: nil))
    try docB.removePage(b2)
    #expect(await store.state(of: toB.target) == .pageTrashed)
    try docB.restoreTrashedPage(b2)
    #expect(await store.state(of: toB.target) == .ok(pageIndex: 1))
    try store.trashNotebook(c)
    #expect(await store.state(of: toC.target) == .notebookTrashed)
    try store.purgeNotebook(c)
    #expect(await store.state(of: toC.target) == .purged)
    #expect(await store.state(of: LinkTarget(notebookID: b, pageID: UUID())) == .notFound)
    #expect(await store.state(of: LinkTarget(notebookID: UUID())) == .notFound)

    // Trashing the source hides its links; restoring brings them back.
    try store.trashNotebook(a)
    #expect(store.backlinks(to: b).isEmpty)
    try store.restoreNotebook(a)
    #expect(store.backlinks(to: b).count == 1)

    // Undo and redo are synced edits.
    store.sync.clearPending(store.sync.pending)
    try docA.undo()
    #expect(docA.notebook.pages[0].links.isEmpty && store.sync.pending.contains(.page(a, a1)))
    #expect(docA.notebook.sync!.pages[a1]!.links[toB.id]?.on == false)
    try checkInvariants(docA, "undo links")
    store.sync.clearPending(store.sync.pending)
    try docA.redo()
    #expect(docA.notebook.pages[0].links.count == 2 && store.sync.pending.contains(.page(a, a1)))
    try docA.save()

    // A target from a newer app is unreadable: first through its notebook.json, then through the index.
    let d = try store.createNotebook(title: "D", coverColor: .black)
    let file = Layout.notebookFile(Layout.package(root, d.id))
    var dict = try readJSON(file)
    dict["formatVersion"] = 99
    try writeJSON(dict, to: file)
    #expect(await store.state(of: LinkTarget(notebookID: d.id, pageID: d.firstPageID)) == .unreadable)
    try FileManager.default.removeItem(at: root.appending(path: "index.bin"))
    #expect(try await freshStore(root).state(of: LinkTarget(notebookID: d.id)) == .unreadable)
}

/// JSON has no NaN or infinity: a non-finite rect must not reach notebook.json, or every later save throws.
@Test @MainActor func nonFiniteLinkRectsNeverBreakSaving() throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, p) = try store.newNotebook()
    let a = doc.notebook.id
    let bad = PageLink(rect: .null, target: LinkTarget(notebookID: a))
    let badZoom = PageLink(rect: CGRect(x: 1, y: 2, width: 3, height: 4),
                           target: LinkTarget(notebookID: a, pageID: p, rect: CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)))
    try doc.setLinks([bad, badZoom], forPage: p)
    try doc.save()
    let links = try Layout.readNotebook(Layout.package(root, a)).pages[0].links
    #expect(links.map(\.id) == [badZoom.id] && links[0].target.rect == nil && links[0].target.pageID == p)
}

/// Unknown rules from a newer app keep integers above 2^53 exactly.
@Test func jsonValueKeepsBigIntegers() throws {
    let v = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"n":9007199254740993,"f":1.5}"#.utf8))
    let out = String(decoding: try JSONEncoder().encode(v), as: UTF8.self)
    #expect(out.contains("9007199254740993") && out.contains("1.5"))
}

// MARK: 4. Smart folders

@Test func smartFolderRulesEvaluate() {
    let now = Date(timeIntervalSinceReferenceDate: 100_000_000), day = 86_400.0
    let school = Folder(name: "School"), math = Folder(name: "Math", parentID: school.id), work = Folder(name: "Work")
    var gone = Folder(name: "Gone")
    gone.deletedAt = now
    let (t1, t2, dead) = (UUID(), UUID(), UUID())
    func nb(_ title: String, folders: Set<UUID> = [], tags: Set<UUID> = [], fav: Bool = false, created: Double, modified: Double,
            pages: [Set<UUID>] = [[]], pdf: Bool = false, trashed: Bool = false) -> NotebookSummary {
        var n = Notebook(title: title, createdAt: now.addingTimeInterval(-created * day))
        for t in pages { n.insertPage(PageInfo(pdfBacking: pdf ? PDFPageRef(assetID: "x", pageIndex: 0) : nil, tagIDs: t)) }
        n.folderIDs = folders; n.tagIDs = tags; n.isFavorite = fav
        n.modifiedAt = now.addingTimeInterval(-modified * day)
        if trashed { n.deletedAt = now }
        return NotebookSummary(n)
    }
    let algebra = nb("Algebra", folders: [math.id], tags: [t1, t2], fav: true, created: 100, modified: 1, pages: [[], [t2]])
    let essay = nb("Essay", folders: [work.id], tags: [t1], created: 50, modified: 10, pages: [[t2, dead], []])
    let scan = nb("Scan", created: 5, modified: 40, pdf: true)
    let old = nb("Old", folders: [school.id, gone.id], tags: [dead], created: 400, modified: 400)
    let binned = nb("Binned", tags: [t1, t2], created: 1, modified: 1, pages: [[t2]], trashed: true)
    let all = [binned, old, scan, essay, algebra]
    let names = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.title) })

    let cases: [(rules: [QueryRule], notebooks: [String], pages: [String])] = [
        ([], ["Algebra", "Essay", "Scan", "Old"], []),
        ([.tagsAny([t1])], ["Algebra", "Essay"], []),
        ([.tagsAny([t2])], ["Algebra"], ["Algebra 1", "Essay 0"]),
        ([.tagsAll([t1, t2])], ["Algebra"], []),
        ([.tagsAll([t2, dead])], ["Algebra"], ["Algebra 1", "Essay 0"]),   // dead ids ignored
        ([.tagsAny([dead])], [], []),
        ([.tagsAll([dead])], [], []),
        ([.folder(school.id, includeSubfolders: false)], ["Old"], []),
        ([.folder(school.id, includeSubfolders: true)], ["Algebra", "Old"], []),
        ([.folder(gone.id, includeSubfolders: true)], [], []),
        ([.favorite(true)], ["Algebra"], []),
        ([.favorite(false)], ["Essay", "Scan", "Old"], []),
        ([.modified(DateRange(lastDays: 7))], ["Algebra"], []),
        ([.modified(DateRange(from: now - 20 * day, to: now - 5 * day))], ["Essay"], []),
        ([.created(DateRange(lastDays: 60))], ["Essay", "Scan"], []),
        ([.created(DateRange(to: now - 300 * day))], ["Old"], []),
        ([.hasPDF(true)], ["Scan"], []),
        ([.hasPDF(false)], ["Algebra", "Essay", "Old"], []),
        ([.tagsAny([t1, t2]), .favorite(false)], ["Essay"], ["Essay 0"]),   // AND; a page's other rules use its notebook
        ([.tagsAny([t2]), .folder(work.id, includeSubfolders: false)], [], ["Essay 0"]),
    ]
    for c in cases {
        let r = LibraryQueryEvaluator.evaluate(LibraryQuery(rules: c.rules), summaries: all, folders: [school, math, work, gone],
                                               liveTagIDs: [t1, t2], now: now) { _ in nil }
        #expect(r.notebooks.map(\.title) == c.notebooks, "\(c.rules)")
        #expect(r.pages.map { "\(names[$0.notebookID]!) \($0.pageIndex)" } == c.pages, "\(c.rules)")
        #expect(r.pages.allSatisfy { !$0.tagIDs.contains(dead) } && !r.needsNewerApp)
    }
}

@Test @MainActor func smartFoldersWithPDFTextUnknownRulesAndRoundTrip() async throws {
    let store = try freshStore(), root = store.rootURL
    let tag = try store.createTag(name: "Bio")
    let scan = try store.importPDF(data: blankPDF(), title: "Scan")
    let notes = try store.createNotebook(title: "Notes", coverColor: .black)
    let lab = try store.createNotebook(title: "Photosynthesis lab", coverColor: .black)
    #expect(try store.matches(LibraryQuery(rules: [.hasPDF(true)])).notebooks.map(\.id) == [scan.id])

    // Text through a real search index: typed text on one page of Notes, plus Lab's title.
    let doc = try store.openNotebook(notes.id)
    let p0 = doc.notebook.pages[0], p1 = try doc.addPage()
    try doc.apply(.add([.text(TextElement(frame: CGRect(x: 0, y: 0, width: 200, height: 20), text: "photosynthesis in leaves"))]), to: p0.id)
    try doc.setTags([tag.id], forPage: p0.id)
    try doc.setTags([tag.id], forPage: p1.id)
    try doc.save()
    let index = try SearchIndex(rootURL: root)
    let indexer = SearchIndexer(index: index)
    try indexer.indexTitle(notebookID: lab.id, title: lab.title)
    for p in doc.notebook.pages { _ = try await indexer.indexPage(notebookID: notes.id, page: p, content: try doc.content(for: p.id), pdfURL: nil) }

    let text = try store.matches(LibraryQuery(rules: [.text("photo")]), search: index)
    #expect(Set(text.notebooks.map(\.id)) == [notes.id, lab.id] && text.pages.isEmpty)
    let taggedText = try store.matches(LibraryQuery(rules: [.tagsAny([tag.id]), .text("photosynthesis")]), search: index)
    #expect(taggedText.pages.map(\.pageID) == [p0.id] && taggedText.notebooks.isEmpty)
    #expect(try store.matches(LibraryQuery(rules: [.text("photo")])).notebooks.isEmpty, "no index: nothing matches")
    #expect(try index.matchingPages(query: "photo") == [notes.id: [p0.id], lab.id: []])

    // CRUD round-trips; deletes are tombstones.
    let sf = try store.createSmartFolder(name: "Bio pages", query: LibraryQuery(rules: [.tagsAny([tag.id])]))
    let gone = try store.createSmartFolder(name: "Old", query: LibraryQuery(rules: [.favorite(true)]))
    try store.updateSmartFolder(sf.id, name: "Biology", query: LibraryQuery(rules: [.tagsAll([tag.id]), .modified(DateRange(lastDays: 30))]))
    try store.deleteSmartFolder(gone.id)
    let reloaded = try freshStore(root)
    #expect(reloaded.smartFolders.map(\.name) == ["Biology"])
    #expect(reloaded.smartFolders[0].query == LibraryQuery(rules: [.tagsAll([tag.id]), .modified(DateRange(lastDays: 30))]))
    #expect(reloaded.smartFolders[0].modifiedAt > sf.modifiedAt)
    let libraryURL = root.appending(path: "library.json")
    let saved = (try readJSON(libraryURL)["smartFolders"] as! [[String: Any]])
    #expect(saved.count == 2 && saved.contains { $0["deletedAt"] != nil })

    // A rule from a newer app, and a known rule with bad fields: kept, and the query matches nothing.
    var file = try readJSON(libraryURL)
    var folders = file["smartFolders"] as! [[String: Any]]
    var query = folders[0]["query"] as! [String: Any]
    query["rules"] = (query["rules"] as! [Any]) + [["type": "hasAudio", "value": true, "minutes": 3]]
    folders[0]["query"] = query
    folders.append(["id": UUID().uuidString, "name": "Bad", "createdAt": 0, "modifiedAt": 0,
                    "query": ["rules": [["type": "tagsAny", "tags": "x"]]]])
    file["smartFolders"] = folders
    try writeJSON(file, to: libraryURL)
    let newer = try freshStore(root)
    #expect(newer.smartFolders.count == 2 && newer.smartFolders.allSatisfy(\.query.hasUnknownRules))
    for f in newer.smartFolders {
        let r = try newer.matches(f.query)
        #expect(r.needsNewerApp && r.notebooks.isEmpty && r.pages.isEmpty)
    }
    try newer.createFolder(name: "Rewrite")
    let rules = (try readJSON(libraryURL)["smartFolders"] as! [[String: Any]]).flatMap { ($0["query"] as! [String: Any])["rules"] as! [[String: Any]] }
    #expect(rules.contains { $0["type"] as? String == "hasAudio" && $0["minutes"] as? Int == 3 })
    #expect(rules.contains { $0["type"] as? String == "tagsAny" && $0["tags"] as? String == "x" })
}

// MARK: 5. Tag deletion

@Test @MainActor func deletingATagStripsItEverywhereThroughStampedWrites() throws {
    let store = try freshStore(), root = store.rootURL
    let tag = try store.createTag(name: "Math"), keep = try store.createTag(name: "Keep")
    let sf = try store.createSmartFolder(name: "Math", query: LibraryQuery(rules: [.tagsAny([tag.id])]))
    // Open notebook: notebook tag, two live pages, one trashed page.
    let a = try store.createNotebook(title: "A", coverColor: .black).id
    let doc = try store.openNotebook(a)
    let (p0, p1, p2) = (doc.notebook.pages[0].id, try doc.addPage().id, try doc.addPage().id)
    for p in [p0, p1, p2] { try doc.setTags([tag.id, keep.id], forPage: p) }
    try doc.removePage(p2)
    try doc.save()
    try store.setTags(a, [tag.id])
    // Closed notebook, tagged through the closed path.
    let b = try store.createNotebook(title: "B", coverColor: .black)
    let bp = try #require(b.firstPageID)
    try store.setPageTags(notebookID: b.id, pageID: bp, [tag.id])
    let bMeta = try Layout.readNotebook(Layout.package(root, b.id)).sync!.pages[bp]!
    #expect(bMeta.tags[tag.id]?.on == true)
    #expect(try store.matches(sf.query).pages.count == 3)
    // Closed notebook whose only use of the tag is on a trashed page.
    let c = try store.createNotebook(title: "C", coverColor: .black).id
    let cp: UUID
    do {
        let cdoc = try store.openNotebook(c)
        cp = try cdoc.addPage().id
        try cdoc.setTags([tag.id], forPage: cp)
        try cdoc.removePage(cp)
        try cdoc.save()
    }
    #expect(try Layout.readNotebook(Layout.package(root, c)).sync!.trashedPages.first?.tagIDs == [tag.id])

    let before = doc.notebook.sync!.pages
    store.sync.clearPending(store.sync.pending)
    let generation = store.indexGeneration
    try store.deleteTag(tag.id)
    #expect(store.indexGeneration == generation + 1, "the index is written once")

    #expect(store.tags.map(\.id) == [keep.id])
    let tombstone = (try readJSON(root.appending(path: "library.json"))["tags"] as! [[String: Any]]).first { $0["id"] as? String == tag.id.uuidString }
    #expect(tombstone?["deletedAt"] != nil)
    #expect(!doc.notebook.tagIDs.contains(tag.id))
    for p in doc.notebook.pages + doc.notebook.sync!.trashedPages {
        #expect(p.tagIDs == [keep.id])
        let m = doc.notebook.sync!.pages[p.id]!
        #expect(m.tags[tag.id]?.on == false && m.tags[tag.id]!.s > before[p.id]!.tags[tag.id]!.s && m.tags[keep.id] == before[p.id]!.tags[keep.id])
        #expect(m.content == before[p.id]!.content, "untagging never revives or raises content")
    }
    try checkInvariants(doc, "after deleteTag")
    let bAfter = try Layout.readNotebook(Layout.package(root, b.id))
    #expect(bAfter.pages[0].tagIDs.isEmpty && bAfter.sync!.pages[bp]!.tags[tag.id]!.on == false && bAfter.sync!.pages[bp]!.tags[tag.id]!.s > bMeta.tags[tag.id]!.s)
    let cAfter = try Layout.readNotebook(Layout.package(root, c))
    #expect(cAfter.sync!.trashedPages.first?.tagIDs == [] && cAfter.sync!.pages[cp]!.tags[tag.id]?.on == false && !cAfter.pages.contains { $0.id == cp })
    #expect(store.sync.pending.isSuperset(of: [.notebook(a), .page(a, p0), .page(a, p1), .page(a, p2), .page(b.id, bp), .page(c, cp)]))
    let r = try store.matches(sf.query)
    #expect(r.notebooks.isEmpty && r.pages.isEmpty && store.tagged(tag.id).pages.isEmpty)
    let again = try store.createTag(name: "math")
    #expect(again.id != tag.id)
    try store.deleteTag(tag.id)   // already deleted: no-op
}

// MARK: 6. Benchmark

/// 5,000 notebooks × 4 pages; ~10% of pages carry 1–2 of 50 tags, 2% a link. Packages are written straight to
/// disk (`createNotebook` rewrites the index per call, which would make setup O(n²)), notebook.json only.
@Test @MainActor func tagFilter5000Notebooks() throws {
    let root = syncRoot()
    defer { try? FileManager.default.removeItem(at: root) } // the largest library of the tests: don't keep it until the run ends
    let setup = try freshStore(root)
    let pool = try (0..<50).map { try setup.createTag(name: "t\($0)").id }
    var rng = SplitMix64(seed: 42)
    let ids = (0..<5_000).map { _ in UUID() }
    try FileManager.default.createDirectory(at: Layout.notebooksDir(root), withIntermediateDirectories: true)
    for (i, id) in ids.enumerated() {
        var n = Notebook(id: id, title: "Notebook \(i)")
        for _ in 0..<4 {
            var p = PageInfo()
            if Int.random(in: 0..<10, using: &rng) == 0 {
                p.tagIDs = Set((0..<Int.random(in: 1...2, using: &rng)).map { _ in pool.randomElement(using: &rng)! })
            }
            if Int.random(in: 0..<50, using: &rng) == 0 {
                p.links = [PageLink(rect: .zero, target: LinkTarget(notebookID: ids.randomElement(using: &rng)!))]
            }
            n.insertPage(p)
        }
        n.isFavorite = i % 7 == 0
        if Int.random(in: 0..<5, using: &rng) == 0 { n.tagIDs = [pool.randomElement(using: &rng)!] }
        n.modifiedAt = Date(timeIntervalSinceNow: -Double(Int.random(in: 0..<60, using: &rng)) * 86_400)
        n.sync = .initial(n, stamp: Stamp(millis: 1, counter: 0, replica: 0))
        let package = Layout.package(root, id)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        try Layout.write(n, to: Layout.notebookFile(package))
    }

    func timed(_ work: () throws -> Void) rethrows -> Double {
        let start = ContinuousClock.now
        try work()
        return ms(ContinuousClock.now - start)
    }
    func p95(_ work: () throws -> Void) rethrows -> Double { try (0..<20).map { _ in try timed(work) }.sorted()[18] }

    let rebuilt = LibraryStore(rootURL: root)
    let rebuild = try timed { try rebuilt.load() }
    #expect(!rebuilt.lastLoadUsedIndex && rebuilt.notebooks.count == 5_000)
    let store = LibraryStore(rootURL: root)
    let fromIndex = try timed { try store.load() }
    #expect(store.lastLoadUsedIndex && store.notebooks.count == 5_000)
    let indexKiB = ((try FileManager.default.attributesOfItem(atPath: root.appending(path: "index.bin").path)[.size] as? Int) ?? 0) / 1024

    // An open document with an unsaved tag: queries pay for the overlay too.
    let open = try store.openNotebook(ids[0])
    let fresh = open.notebook.pages[0].id
    try open.setTags([pool[0]], forPage: fresh)
    #expect(store.tagged(pool[0]).pages.contains { $0.pageID == fresh })

    var view = LibraryMatches(notebooks: [], pages: [], needsNewerApp: false)
    let tagView = p95 { view = store.tagged(pool[0]) }
    let query = LibraryQuery(rules: [.tagsAll([pool[0], pool[1]]), .favorite(false), .modified(DateRange(lastDays: 30))])
    let combined = try p95 { _ = try store.matches(query) }
    print(String(format: "[bench] 5,000 notebooks: rebuild %.0f ms, index load %.0f ms, index.bin %d KiB; tag view p95 %.2f ms (%d pages, %d notebooks); 3-rule query p95 %.2f ms (1 unsaved doc)",
                 rebuild, fromIndex, indexKiB, tagView, view.pages.count, view.notebooks.count, combined))
    #expect(!view.pages.isEmpty && open.hasUnsavedChanges)
    #expect(tagView < 50 && combined < 50)
}

// MARK: Links move with the lasso (ADR-019)

@Test func linksInsideASelectionMoveAndScaleWithIt() {
    let target = LinkTarget(notebookID: UUID(), pageID: UUID(), rect: nil)
    let selection = CGRect(x: 100, y: 100, width: 50, height: 20)
    let inside = PageLink(rect: selection.insetBy(dx: -5, dy: -5), target: target)    // made from this selection
    let edge = PageLink(rect: CGRect(x: 152, y: 118, width: 4, height: 4), target: target)   // centre within the 5 pt pad
    let outside = PageLink(rect: CGRect(x: 300, y: 300, width: 20, height: 20), target: target)
    let moved = PageEditing.links([inside, edge, outside], inside: selection, applying: CGAffineTransform(translationX: 10, y: -4))
    #expect(moved.map(\.id) == [inside.id, edge.id, outside.id])
    #expect(moved[0].rect == inside.rect.offsetBy(dx: 10, dy: -4) && moved[1].rect == edge.rect.offsetBy(dx: 10, dy: -4))
    #expect(moved[2] == outside)
    let scaled = PageEditing.links([inside, outside], inside: selection, applying: PageEditing.scaling(by: 2, around: selection.origin))
    #expect(scaled[0].rect == CGRect(x: 90, y: 90, width: 120, height: 60))
    #expect(scaled[1] == outside)
    #expect(PageEditing.links([inside], inside: .null, applying: .identity) == [inside])
}

@Test @MainActor func aLassoMoveCarriesLinksInOneUndoStepAndSyncs() async throws {
    let (sa, a, sb, b, page) = try twoDevices(), id = a.notebook.id
    let s = inkStroke(100)
    let bounds = s.bounds
    let link = PageLink(rect: bounds.insetBy(dx: -5, dy: -5), target: LinkTarget(notebookID: id, pageID: page, rect: nil))
    let far = PageLink(rect: CGRect(x: 400, y: 400, width: 10, height: 10), target: LinkTarget(notebookID: id, pageID: nil, rect: nil))
    try a.apply(.add([s]), to: page)
    try a.setLinks([link, far], forPage: page)
    let before = a.notebook.pages[0].links

    let moved = PageEditing.translate([s], dx: 30, dy: 0)
    try a.apply(.update(moved), to: page, links: PageEditing.links(before, inside: bounds, applying: CGAffineTransform(translationX: 30, y: 0)))
    #expect(try a.content(for: page).elements == moved)
    #expect(a.notebook.pages[0].links.first { $0.id == link.id }?.rect == link.rect.offsetBy(dx: 30, dy: 0))
    #expect(a.notebook.pages[0].links.first { $0.id == far.id } == far)

    try push(sa, a, into: sb, b)
    #expect(b.notebook.pages[0].links == a.notebook.pages[0].links)
    #expect(try b.content(for: page).elements == moved)

    try a.undo()
    #expect(try a.content(for: page).elements == [s])
    #expect(a.notebook.pages[0].links == before, "one undo puts both back")
    // Links that don't change make an element-only step; nothing changed makes no step.
    try a.apply(.update(moved), to: page, links: before)
    #expect(a.notebook.pages[0].links == before)
    try a.undo()
    #expect(try a.content(for: page).elements == [s])
    #expect(a.notebook.pages[0].links == before)
}
