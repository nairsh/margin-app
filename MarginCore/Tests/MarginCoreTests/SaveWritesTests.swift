import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Which files a save and an open write, and how many bytes (THE-71).

/// The files under `root`, to tell what was written since. An atomic write makes a new file (another inode); an append
/// makes the same one longer.
private struct Files {
    private struct Entry: Equatable { var inode: UInt64; var size: Int; var date: Date }
    private var entries: [String: Entry] = [:]

    init(_ root: URL) {
        let fm = FileManager.default
        for path in (try? fm.subpathsOfDirectory(atPath: root.path)) ?? [] {
            guard let a = try? fm.attributesOfItem(atPath: root.appending(path: path).path), a[.type] as? FileAttributeType == .typeRegular else { continue }
            entries[path] = Entry(inode: (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0, size: (a[.size] as? NSNumber)?.intValue ?? 0,
                                  date: a[.modificationDate] as? Date ?? .distantPast)
        }
    }

    /// Bytes written per file since `old`, by file name.
    func written(since old: Files) -> [String: Int] {
        var out: [String: Int] = [:]
        for (path, e) in entries where old.entries[path] != e {
            let was = old.entries[path]
            let appended = was.map { $0.inode == e.inode && $0.size < e.size } ?? false
            out[path.split(separator: "/").last.map(String.init) ?? path, default: 0] += appended ? e.size - was!.size : e.size
        }
        return out
    }
}

private func ink(_ i: Int, points: Int = 60) -> CanvasElement {
    .stroke(Stroke(tool: .pen, color: .black, width: 2, points: (0..<points).map {
        StrokePoint(x: Float(i % 50) * 9 + Float($0) * 0.37, y: Float(i / 50) * 11 + Float($0 % 13) * 0.61, pressure: 0.5 + Float($0 % 7) / 20)
    }))
}

@MainActor private struct Case {
    let root = testTempURL("SaveWrites")
    let store: LibraryStore
    let doc: NotebookDocument
    let page: UUID
    var package: URL { doc.packageURL }

    /// `full`: 500 pages, 2,000 strokes on the first, and moves that fill undo.json (8 MB).
    init(full: Bool, others: Int = 0) async throws {
        let store = try freshStore(root)
        self.store = store
        try store.withOneIndexWrite { for i in 0..<others { try store.createNotebook(title: "Other \(i)", coverColor: .black) } }
        (doc, page) = try store.newNotebook("Writes")
        await doc.loadUndo()
        if full {
            try doc.appendImportedPages((1..<500).map { _ in (PageInfo(), nil) })
            try doc.apply(.add((0..<2_000).map { ink($0) }), to: page)
            var moved = (0..<12).map { ink($0) }
            try doc.apply(.add(moved), to: page)
            for _ in 0..<200 {
                moved = PageEditing.translate(moved, dx: 1, dy: 0)
                try doc.apply(.update(moved), to: page)
            }
        } else {
            for i in 0..<20 { try doc.apply(.add([ink(i)]), to: page) }
        }
        try await save()
    }
    func save() async throws { try await doc.saveInBackground() }
    /// About 10 s of handwriting, then the autosave. What it wrote.
    @discardableResult func writeAndSave(strokes: Int = 10, wait: Bool = true) async throws -> [String: Int] {
        for i in 0..<strokes { try doc.apply(.add([ink(i)]), to: page) }
        let before = Files(root)
        try await save()
        if wait { try await Task.sleep(for: .milliseconds(200)) }   // index.bin follows on its own queue
        return Files(root).written(since: before)
    }
}

private func report(_ name: String, _ w: [String: Int]) {
    let list = w.sorted { $0.value > $1.value }.map { "\($0.key.count > 40 ? "page" + $0.key.suffix(6) : $0.key) \($0.value)" }.joined(separator: ", ")
    print("[writes] \(name): \(w.count) files, \(w.values.reduce(0, +)) bytes: \(list)")
}

@MainActor struct SaveWritesTests {
    /// Ten seconds of handwriting is about 16 KB. With 200 undo steps (8 MB) the save used to write them all again.
    @Test(arguments: [(false, 0), (true, 0), (true, 300)]) func anAutosaveWritesOnlyTheNewUndoSteps(full: Bool, others: Int) async throws {
        let c = try await Case(full: full, others: others)
        for i in 1...3 {
            let written = try await c.writeAndSave()
            report("autosave \(i) full=\(full) others=\(others)", written)
            #expect(try #require(written["undo.json"]) < 30_000)
            #expect(UndoFile.read(c.package, notebook: c.doc.notebook.id) == c.doc.undoFile())
        }
    }

    /// The date of the opening goes to the index, off the main thread. The notebook itself isn't touched.
    @Test(arguments: [false, true]) func openingWritesNothingInTheNotebook(full: Bool) async throws {
        let c = try await Case(full: full)
        let again = try freshStore(c.root)
        try await Task.sleep(for: .milliseconds(200))
        let before = Files(c.root)
        let doc = try again.openNotebook(c.doc.notebook.id)
        await doc.loadUndo()
        for _ in 0..<400 where Files(c.root).written(since: before).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let written = Files(c.root).written(since: before)
        report("open full=\(full)", written)
        #expect(Set(written.keys) == ["index.bin"])
    }

    /// As on a full disk: no file can be made. Reading works, and so does the date in Recents until the app ends.
    @Test func aNotebookOpensWhenNothingCanBeWritten() async throws {
        let c = try await Case(full: false)
        let id = c.doc.notebook.id, fm = FileManager.default
        let again = try freshStore(c.root)
        try await Task.sleep(for: .milliseconds(200))
        // For root, folder permissions stop nothing: a folder where the index goes stops everyone.
        let index = c.root.appending(path: "index.bin")
        try fm.removeItem(at: index)
        try fm.createDirectory(at: index.appending(path: "in the way"), withIntermediateDirectories: true)
        let folders = [c.root, Layout.notebooksDir(c.root), c.package, Layout.pagesDir(c.package)]
        for f in folders { try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.path) }
        defer { for f in folders { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path) } }
        let was = try #require(again.summary(id)?.lastOpenedAt)
        let doc = try again.openNotebook(id)
        await doc.loadUndo()
        #expect(try doc.content(for: c.page).elements.count == 20 && doc.canUndo)
        #expect(try #require(again.summary(id)?.lastOpenedAt) > was)
    }

    // MARK: undo.json

    /// Any work, saved now and then: what a relaunch reads is always what the document held at its last save, and a file
    /// cut off anywhere (the app ended while appending) is what it held at the one before.
    @Test(arguments: 1...6) func theUndoFileIsAlwaysTheStacksOfASave(seed: UInt64) async throws {
        var rng = SplitMix64(seed: seed)
        let store = try freshStore()
        let (doc, page) = try store.newNotebook(), id = doc.notebook.id
        await doc.loadUndo()
        let url = UndoFile.url(doc.packageURL)
        var before: UndoFile?, bytesBefore = 0, appends = 0, wholes = 0
        for round in 0..<60 {
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                let elements = try doc.content(for: page).elements
                switch Int.random(in: 0..<9, using: &rng) {
                case 0, 1: try doc.undo()
                case 2: try doc.redo()
                case 3 where !elements.isEmpty: try doc.apply(.remove([elements.randomElement(using: &rng)!.id]), to: page)
                case 4 where !elements.isEmpty:
                    try doc.apply(.update(PageEditing.translate(Array(elements.prefix(3)), dx: 1, dy: 2)), to: page)
                case 5: try doc.addPage()
                case 6 where doc.notebook.pages.count > 1: try doc.removePage(doc.notebook.pages.last!.id)   // changes older steps too
                case 7: try doc.setTitle("Line\nbreak \(round)")
                default: for i in 0..<12 { try doc.apply(.add([ink(i, points: 5)]), to: page) }   // past the limit of 200
                }
            }
            if Int.random(in: 0..<10, using: &rng) == 0 { doc.checkpoint() }
            try await doc.saveInBackground()
            #expect(!doc.isUnwritten && doc.isOnDisk)
            let now = try #require(UndoFile.read(doc.packageURL, notebook: id))
            #expect(now == doc.undoFile(), "round \(round)")
            let bytes = try Data(contentsOf: url)
            if bytes.filter({ $0 == UndoChange.newline }).isEmpty { wholes += 1 } else if bytes.count > bytesBefore, let before {
                appends += 1
                for cut in [bytesBefore, bytesBefore + 1, (bytesBefore + bytes.count) / 2, bytes.count - 1] {
                    let package = testTempURL("UndoCut")
                    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
                    try bytes.prefix(cut).write(to: UndoFile.url(package))
                    #expect(UndoFile.read(package, notebook: id) == before, "round \(round), cut at \(cut) of \(bytes.count)")
                }
            }
            (before, bytesBefore) = (now, bytes.count)
        }
        #expect(appends > 20 && wholes > 0)
    }

    /// Versions of the app from before THE-71 decode the whole file at once.
    @Test func aCheckpointLeavesTheFileOlderVersionsRead() async throws {
        let c = try await Case(full: false)
        let url = UndoFile.url(c.package)
        try await c.writeAndSave()
        // With appended steps an older version starts without undo, rather than with steps older than the page.
        #expect(throws: (any Error).self) { try JSONDecoder().decode(UndoFile.self, from: Data(contentsOf: url)) }
        c.doc.checkpoint()
        #expect(c.doc.isUnwritten)
        try await c.save()
        #expect(!c.doc.isUnwritten)
        #expect(try JSONDecoder().decode(UndoFile.self, from: Data(contentsOf: url)) == c.doc.undoFile())
        let before = Files(c.root)
        c.doc.checkpoint()
        try await c.save()
        #expect(Files(c.root).written(since: before).isEmpty, "nothing changed since")
    }

    /// Appending stops when the file has doubled, so it stays small and all the writing about twice the steps.
    @Test func theUndoFileIsWrittenWholeOnceItHasDoubled() async throws {
        let c = try await Case(full: false)
        let url = UndoFile.url(c.package)
        var total = 0, wholes = 0
        for _ in 0..<60 {
            total += try await c.writeAndSave(wait: false)["undo.json"] ?? 0
            let bytes = try Data(contentsOf: url)
            #expect(bytes.count <= 2 * max(UndoOnDisk.minAppend, c.doc.undoFile().undo.count * 2_400))
            if !bytes.contains(UndoChange.newline) { wholes += 1 }
            #expect(UndoFile.read(c.package, notebook: c.doc.notebook.id) == c.doc.undoFile())
        }
        #expect((1...6).contains(wholes))
        #expect(total < 5_000_000, "60 saves of 22 KB of steps; whole files would be 23 MB")
    }

    /// The disk was full, or something else replaced the file: the next save writes it whole.
    @Test func aFileThatCannotBeAppendedToIsReplaced() async throws {
        let c = try await Case(full: false)
        let id = c.doc.notebook.id, url = UndoFile.url(c.package)
        try Data("{}".utf8).write(to: url)
        try await c.writeAndSave()
        #expect(UndoFile.read(c.package, notebook: id) == c.doc.undoFile())
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.appending(path: "in the way"), withIntermediateDirectories: true)
        try await c.writeAndSave()
        #expect(!c.doc.hasUnsavedChanges && !c.doc.isOnDisk, "the ink is saved, the steps aren't")
        try FileManager.default.removeItem(at: url)
        try await c.writeAndSave()
        #expect(c.doc.isOnDisk)
        #expect(UndoFile.read(c.package, notebook: id) == c.doc.undoFile())
    }

    /// Killed at each step of an autosave: undo goes on from that save or the one before, and takes off only its own ink.
    @Test(arguments: [WriteStep.afterPack, .afterBeforeRecords, .afterGainingPages, .afterPageFiles, .afterNotebook, .afterAfterRecords])
    func afterAKillUndoGoesOnFromTheLastSave(step: WriteStep) async throws {
        struct Killed: Error {}
        let c = try await Case(full: false)
        let id = c.doc.notebook.id
        try await c.writeAndSave()
        let saved = c.doc.undoFile(), inkSaved = try c.doc.content(for: c.page).elements
        let last = (0..<3).map { ink(100 + $0) }
        for e in last { try c.doc.apply(.add([e]), to: c.page) }
        c.doc.writer.fault = { if $0 == step { throw Killed() } }
        await #expect(throws: Killed.self) { try await c.save() }

        let doc = try freshStore(c.root).openNotebook(id)
        await doc.loadUndo()
        let inkNow = try doc.content(for: c.page).elements
        #expect(inkNow == inkSaved || inkNow == inkSaved + last)
        #expect(doc.undoFile() == (step == .afterAfterRecords ? c.doc.undoFile() : saved))
        while doc.canUndo { #expect(try doc.undo()?.skipped == 0) }
        #expect(try doc.content(for: c.page).elements == (step == .afterGainingPages || step == .afterPageFiles || step == .afterNotebook ? last : []))
        while doc.canRedo { #expect(try doc.redo()?.skipped == 0) }
        #expect(try Set(doc.content(for: c.page).elements.map(\.id)) == Set(inkNow.map(\.id)))
    }

    // MARK: Recents

    /// Two notebooks, both edited; then the first is only opened to read, so its date is in the index alone.
    private func onlyRead() async throws -> (store: LibraryStore, read: UUID, edited: UUID) {
        let store = try freshStore(), root = store.rootURL
        let ids = try ["Read", "Edited"].map { try store.newNotebook($0).doc.notebook.id }, (read, edited) = (ids[0], ids[1])
        for id in ids {
            let doc = try store.openNotebook(id)
            await doc.loadUndo()
            try doc.setTitle("New")
            try doc.save()
        }
        for _ in 0..<200 where store.openDocument(read) != nil { try await Task.sleep(for: .milliseconds(5)) }
        let was = Files(root)
        _ = try store.openNotebook(read)
        for _ in 0..<200 where Files(root).written(since: was).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(Set(Files(root).written(since: was).keys) == ["index.bin"])
        #expect(recents(store) == [read, edited])
        for _ in 0..<200 where store.openDocument(read) != nil { try await Task.sleep(for: .milliseconds(5)) }
        return (store, read, edited)
    }
    private func recents(_ store: LibraryStore) -> [UUID] {
        LibraryLists().notebooks(.recents, in: store, sort: .name, newestFirst: false).map(\.id)
    }

    /// The index is rebuilt when a notebook appears or goes outside the app, and after an update that changes its version.
    @Test(arguments: ["package gone", "version"]) func recentsKeepTheirOrderWhenTheIndexIsRebuilt(why: String) async throws {
        let (store, read, edited) = try await onlyRead(), root = store.rootURL
        if why == "version" {
            try setIndexVersion(0, root)
        } else {
            let gone = try store.createNotebook(title: "Gone", coverColor: .black).id
            try FileManager.default.removeItem(at: Layout.package(root, gone))
        }
        let again = try freshStore(root)
        #expect(!again.lastLoadUsedIndex)
        #expect(recents(again) == [read, edited])
    }

    /// A change made from the library reads notebook.json, which doesn't have the date.
    @Test func aChangeToAClosedNotebookKeepsItsPlaceInRecents() async throws {
        let (store, read, edited) = try await onlyRead(), root = store.rootURL
        #expect(store.openDocument(read) == nil)
        try store.setFavorite(read, true)
        #expect(recents(store) == [read, edited])
        // As sync does.
        try store.openNotebook(read, touch: false).setTitle("Merged")
        try store.saveAll()
        #expect(recents(store) == [read, edited])
        #expect(recents(try freshStore(root)) == [read, edited])
    }
}
