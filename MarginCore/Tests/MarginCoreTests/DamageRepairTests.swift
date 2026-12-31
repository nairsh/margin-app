import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Repairing a damaged library.json or notebook.json (ADR-032).
@MainActor struct DamageRepairTests {
    private struct Crash: Error {}

    private func setAside(_ dir: URL, _ stem: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(stem + ".corrupt-") }
    }

    /// Changes one top-level value of a JSON file.
    private func edit(_ url: URL, _ change: (inout [String: Any]) -> Void) throws {
        var json = try readJSON(url)
        change(&json)
        try writeJSON(json, to: url)
    }

    // MARK: Reading what is left

    @Test func everyStartOfAFileIsReadAsFarAsItGoes() throws {
        let text = #"{"version":3,"a":[{"n":"x,]}\"{"},{"n":"y"}],"b":{"c":[1,2,[3]],"d":null},"e":"end"}"#
        let whole = Data(text.utf8)
        #expect(JSONSalvage.readable(whole)?.whole == true)
        for n in 0..<whole.count {
            guard let left = JSONSalvage.readable(whole.prefix(n)) else { #expect(n < 13, "\(n)"); continue }
            #expect(!left.whole)
            let json = try #require(try JSONSerialization.jsonObject(with: left.data) as? [String: Any])
            #expect(json["version"] as? Int == 3)
        }
        // Garbage in the middle or after the end: what came before it is still read.
        for bad in [Data(#"{"version":3,"a":[1,2],"#.utf8) + Data(count: 40), whole + Data("}{ more".utf8)] {
            let left = try #require(JSONSalvage.readable(bad))
            #expect((try JSONSerialization.jsonObject(with: left.data) as? [String: Any])?["version"] as? Int == 3)
        }
        #expect(JSONSalvage.readable(Data()) == nil && JSONSalvage.readable(Data(count: 64)) == nil)
        #expect(JSONSalvage.readable(Data("garbage".utf8)) == nil)
    }

    // MARK: Naming what couldn't be read

    @Test func damagedNotebooksAreNamedAndRepairingOneTakesItOffTheList() throws {
        let root = syncRoot(), s = try freshStore(root)
        let ids = try ["Biology", "Algebra"].map { try s.createNotebook(title: $0, coverColor: .black).id }
        let fine = try s.createNotebook(title: "Fine", coverColor: .black).id
        #expect(!s.isPartlyUnreadable)
        // Cut off after the name, and with the index gone: only the file itself still knows the name.
        for (id, text) in [(ids[0], #"{"title":"Biology","modifiedAt":0,"pages":[{"#), (ids[1], "garbage")] {
            try Data(text.utf8).write(to: Layout.notebookFile(Layout.package(root, id)))
        }
        try FileManager.default.removeItem(at: root.appending(path: "index.bin"))
        let opened = LibraryStore(rootURL: root)
        try opened.load()
        #expect(opened.isPartlyUnreadable)
        #expect(opened.notebooks.map(\.id) == [fine])
        let list = opened.unreadableNotebooks()
        #expect(list.map(\.id) == ids)
        #expect(list.map(\.title) == ["Biology", nil], "those without a name come last")
        #expect(list.allSatisfy { $0.isRepairable && $0.changedAt != nil })
        #expect(list[0].changedAt == Date(timeIntervalSinceReferenceDate: 0))

        try opened.repairNotebook(ids[0])
        #expect(opened.unreadableNotebooks().map(\.id) == [ids[1]])
        try opened.repairNotebook(ids[1])
        #expect(!opened.isPartlyUnreadable)
    }

    @Test func aLongListOfNamesEndsInACount() {
        func named(_ n: Int) -> [UnreadableNotebook] {
            (1...n).map { UnreadableNotebook(id: UUID(), title: "N\($0)", changedAt: nil, isRepairable: true) }
        }
        #expect(UnreadableNotebook.names(named(2)) == ["“N1”", "“N2”"])
        #expect(UnreadableNotebook.names(named(6)).last == "“N6”", "never “and 1 more”")
        #expect(UnreadableNotebook.names(named(8)).suffix(2) == ["“N5”", "and 3 more"])
        #expect(UnreadableNotebook.names([UnreadableNotebook(id: UUID(), title: nil, changedAt: nil, isRepairable: false)]) == ["A notebook without a name"])
    }

    @Test func oneQuestionCoversEverythingThatIsDamaged() {
        func offer(_ library: Bool, _ titles: String?...) -> RepairOffer {
            RepairOffer(library: library, notebooks: titles.map { UnreadableNotebook(id: UUID(), title: $0, changedAt: nil, isRepairable: true) })
        }
        #expect(offer(false).isEmpty && !offer(true).isEmpty && !offer(false, "A").isEmpty)
        #expect(offer(true).title == "Repair your folders and tags?")
        #expect(offer(false, "A").title == "Repair “A”?")
        #expect(offer(false, nil).title == "Repair this notebook?")
        #expect(offer(false, "A", nil).title == "Repair 2 notebooks?")
        #expect(offer(true, "A").title == "Repair your folders, tags and “A”?")
        #expect(offer(true, nil).title == "Repair your folders, tags and 1 notebook?")
        #expect(offer(true, "A", "B").title == "Repair your folders, tags and 2 notebooks?")
        #expect(offer(true, "A", "B").message.hasPrefix("“A”\n“B”\n\n"))
        #expect(offer(true).message.contains("Your notebooks aren't changed"))
        #expect(!offer(true, "A").message.contains("aren't changed"), "a notebook is rebuilt too")
    }

    // MARK: Library

    /// Notebooks in a folder, in a subfolder and at the top level, with a tag on a notebook and one on a page.
    private func library() throws -> (root: URL, inFolder: UUID, inSub: UUID, top: UUID, folder: Folder, sub: Folder, tag: MarginCore.Tag, pageTag: MarginCore.Tag) {
        let root = syncRoot(), s = try freshStore(root)
        let folder = try s.createFolder(name: "School"), sub = try s.createFolder(name: "Maths", parent: folder.id)
        let tag = try s.createTag(name: "Exam"), pageTag = try s.createTag(name: "Formula")
        let a = try s.createNotebook(title: "A", coverColor: .black, folderID: folder.id).id
        let b = try s.createNotebook(title: "B", coverColor: .black, folderID: sub.id).id
        let c = try s.createNotebook(title: "C", coverColor: .black).id
        try s.setTags(a, [tag.id])
        let page = try s.openNotebook(b).notebook.pages[0].id
        try s.setPageTags(notebookID: b, pageID: page, [pageTag.id])
        return (root, a, b, c, folder, sub, tag, pageTag)
    }

    /// The library as it opens with `text` in library.json.
    private func opened(_ root: URL, with text: String = "broken") throws -> LibraryStore {
        try Data(text.utf8).write(to: root.appending(path: "library.json"))
        let s = LibraryStore(rootURL: root)
        try? s.load()
        return s
    }

    /// Every notebook is in some folder the library shows, or at the top level.
    private func expectAllVisible(_ s: LibraryStore, _ ids: Set<UUID>, _ note: String = "") {
        var shown = Set(s.notebooks(inFolder: nil).map(\.id))
        for f in s.folders { shown.formUnion(s.notebooks(inFolder: f.id).map(\.id)) }
        #expect(shown == ids, "\(note)")
    }

    /// Library, index and a notebook damaged at once: the folder and tags only that notebook names come back too,
    /// whichever is repaired first.
    @Test(arguments: [false, true]) func aDamagedNotebooksFolderAndTagsAreRecovered(notebookFirst: Bool) throws {
        let l = try library(), package = Layout.package(l.root, l.inSub), notebook = Layout.notebookFile(package)
        try Data(contentsOf: notebook).dropLast(1).write(to: notebook)
        removeIndex(l.root)
        let s = try opened(l.root)
        #expect(s.damagedNotebookIDs == [l.inSub])
        if notebookFirst { _ = try s.repairNotebook(l.inSub) }
        try s.repairLibrary()
        if !notebookFirst { _ = try s.repairNotebook(l.inSub) }
        #expect(Set(s.folders.map(\.id)) == [l.folder.id, l.sub.id])
        #expect(Set(s.tags.map(\.id)) == [l.tag.id, l.pageTag.id])
        expectAllVisible(s, [l.inFolder, l.inSub, l.top])
    }

    @Test func aDamagedLibraryIsRebuiltFromItsNotebooks() throws {
        let l = try library(), file = l.root.appending(path: "library.json"), garbage = Data("broken".utf8)
        try garbage.write(to: file)
        let s = LibraryStore(rootURL: l.root)
        #expect(throws: StorageError.corruptFile(file)) { try s.load() }
        #expect(s.libraryProblem == .damaged)
        #expect(try Data(contentsOf: file) == garbage, "loading repairs nothing by itself")
        #expect(try setAside(l.root, "library").isEmpty)

        let report = try s.repairLibrary()
        #expect(report == LibraryRepair(renamed: 4, incomplete: true))
        #expect(report.message.contains("Recovered Folder"))
        #expect(s.libraryProblem == nil)
        let kept = try setAside(l.root, "library")
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: kept[0]) == garbage)
        #expect(Set(s.folders.map(\.name)) == ["Recovered Folder", "Recovered Folder 2"])
        #expect(Set(s.tags.map(\.id)) == [l.tag.id, l.pageTag.id])
        #expect(s.notebooks(inFolder: l.folder.id).map(\.id) == [l.inFolder] && s.notebooks(inFolder: l.sub.id).map(\.id) == [l.inSub])
        expectAllVisible(s, [l.inFolder, l.inSub, l.top])

        try s.renameFolder(l.folder.id, to: "School")   // writes work again
        let again = try freshStore(l.root)
        #expect(again.folder(for: l.folder.id)?.name == "School" && again.libraryProblem == nil)
        #expect(try setAside(l.root, "library") == kept)
    }

    @Test func aLibraryCutOffAnywhereKeepsWhatIsLeftAndShowsEveryNotebook() throws {
        let l = try library(), file = l.root.appending(path: "library.json"), whole = try Data(contentsOf: file)
        let names: Set<String> = ["School", "Maths", "Exam", "Formula"]
        var best = 0
        for n in Array(stride(from: 0, to: whole.count, by: 37)) + [whole.count - 1] {
            try whole.prefix(n).write(to: file)
            let s = LibraryStore(rootURL: l.root)
            #expect(throws: StorageError.corruptFile(file)) { try s.load() }
            let report = try s.repairLibrary()
            #expect(report.incomplete)
            let found = Set(s.folders.map(\.name) + s.tags.map(\.name))
            best = max(best, found.intersection(names).count)
            #expect(found.subtracting(names).allSatisfy { $0.hasPrefix("Recovered") })
            #expect(s.folders.count == 2 && s.tags.count == 2, "each one still in use")
            expectAllVisible(try freshStore(l.root), [l.inFolder, l.inSub, l.top], "cut at \(n)")
        }
        #expect(best == 4, "only the end was missing: every name is still there")
    }

    @Test func oneBadItemCostsOnlyThatItem() throws {
        let l = try library(), file = l.root.appending(path: "library.json")
        let stamps = try freshStore(l.root).librarySync.folders[l.folder.id.uuidString]
        try edit(file) { json in
            json["folders"] = (json["folders"] as! [[String: Any]]).map { f in
                var f = f
                if f["name"] as? String == "Maths" { f["createdAt"] = "yesterday" }
                return f
            }
        }
        let s = LibraryStore(rootURL: l.root)
        #expect(throws: StorageError.corruptFile(file)) { try s.load() }
        #expect(try s.repairLibrary() == LibraryRepair(renamed: 1, incomplete: true))
        #expect(s.folder(for: l.folder.id)?.name == "School" && s.folder(for: l.sub.id)?.name == "Recovered Folder")
        #expect(Set(s.tags.map(\.name)) == ["Exam", "Formula"])
        #expect(s.librarySync.folders[l.folder.id.uuidString] == stamps && stamps != nil)
        #expect(Set(s.librarySync.folders[l.sub.id.uuidString]!.values) == [.zero])
    }

    @Test func anEmptyLibraryFileIsDamaged() throws {
        let l = try library()
        try Data().write(to: l.root.appending(path: "library.json"))
        let s = LibraryStore(rootURL: l.root)
        #expect(throws: (any Error).self) { try s.load() }
        #expect(s.libraryProblem == .damaged)
        #expect(try s.repairLibrary().renamed == 4)
        expectAllVisible(s, [l.inFolder, l.inSub, l.top])
    }

    @Test func aLibraryFromAnotherVersionIsNeverRepaired() throws {
        let l = try library(), file = l.root.appending(path: "library.json")
        for version in [99, 1] {
            // Whole, and cut off after the version: a newer Margin's file stays a newer Margin's file.
            for text in [#"{"version":\#(version),"folders":[],"new":1}"#, #"{"version":\#(version),"folders":[{"id"#] {
                try Data(text.utf8).write(to: file)
                let s = LibraryStore(rootURL: l.root), refused = StorageError.unsupportedFormatVersion(found: version, supported: 3)
                #expect(throws: refused) { try s.load() }
                #expect(s.libraryProblem == .unavailable)
                #expect(throws: refused) { try s.repairLibrary() }
                #expect(throws: StorageError.libraryNotLoaded) { try s.createFolder(name: "X") }
                #expect(try Data(contentsOf: file) == Data(text.utf8))
                #expect(try setAside(l.root, "library").isEmpty && !s.sync.needsRefetch)
            }
        }
    }

    @Test func aLibraryThatCantBeReadNowIsNeverRepaired() throws {
        let l = try library(), file = l.root.appending(path: "library.json"), before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        let s = LibraryStore(rootURL: l.root)
        #expect(throws: CocoaError.self) { try s.load() }
        #expect(s.libraryProblem == .unavailable)
        #expect(throws: CocoaError.self) { try s.repairLibrary() }
        #expect(try setAside(l.root, "library").isEmpty && !s.sync.needsRefetch)
        // Readable again (the device was unlocked): asking for a repair just loads it.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try s.repairLibrary() == LibraryRepair())
        #expect(s.libraryProblem == nil && s.folder(for: l.folder.id)?.name == "School")
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func anInterruptedLibraryRepairCanBeRepeated() throws {
        let l = try library(), file = l.root.appending(path: "library.json"), garbage = Data("broken".utf8)
        let s = try opened(l.root)
        s.repairFault = { throw Crash() }
        #expect(throws: Crash.self) { try s.repairLibrary() }
        // Same process: nothing half-done in memory. Next launch: still damaged, still offered.
        #expect(s.folders.isEmpty && s.libraryProblem == .damaged)
        #expect(throws: StorageError.libraryNotLoaded) { try s.createFolder(name: "X") }
        #expect(try Data(contentsOf: file) == garbage)
        let next = LibraryStore(rootURL: l.root)
        #expect(throws: StorageError.corruptFile(file)) { try next.load() }
        #expect(try next.repairLibrary().renamed == 4)
        #expect(try setAside(l.root, "library").count == 1, "the copy from the first try is used again")
    }

    /// The server and the other device win over everything the repair guessed, and see no delete.
    @Test func aRepairedLibraryDeletesNothingOnOtherDevices() async throws {
        let l = try library(), (ra, rb) = (l.root, syncRoot())
        // Not the index: it is still being written in the background, and B makes its own.
        try FileManager.default.createDirectory(at: rb, withIntermediateDirectories: true)
        for f in ["Notebooks", "library.json", ".sync"] { try FileManager.default.copyItem(at: ra.appending(path: f), to: rb.appending(path: f)) }
        let a = try freshStore(ra)
        let smart = try a.createSmartFolder(name: "Smart", query: LibraryQuery(rules: [.tagsAny([l.tag.id])]))
        try a.deleteFolder(l.sub.id)   // B still has a notebook in it, and never heard of the delete
        let before = try sortedJSON(a.allFolders) + sortedJSON(a.allTags) + sortedJSON(a.allSmartFolders)

        let b = try opened(rb)
        try b.repairLibrary()
        #expect(b.sync.needsRefetch)
        #expect(b.sync.pendingDeletes.isEmpty)
        b.sync.markPending(b.allSyncKeys())
        #expect(b.outgoingRecords(for: b.sync.pending).isEmpty, "nothing goes out before everything was fetched again")
        #expect(try freshStore(rb).sync.needsRefetch, "also after a relaunch")
        b.sync.clearRefetch()
        #expect(!(try freshStore(rb).sync.needsRefetch))

        // Even if B's guesses arrived first, A keeps its own.
        let guesses = b.outgoingRecords(for: b.libraryKeys()).values.compactMap { $0 }
        #expect(guesses.count == 4)
        #expect(await a.applyIncoming(guesses).held.isEmpty)
        #expect(try sortedJSON(a.allFolders) + sortedJSON(a.allTags) + sortedJSON(a.allSmartFolders) == before)

        // B gets names, the smart folder and the delete back.
        let real = a.outgoingRecords(for: a.libraryKeys()).values.compactMap { $0 }
        #expect(await b.applyIncoming(real).held.isEmpty)
        #expect(b.folders.map(\.name) == ["School"] && Set(b.tags.map(\.name)) == ["Exam", "Formula"])
        #expect(b.smartFolders.map(\.id) == [smart.id])
        #expect(b.allFolders.first { $0.id == l.sub.id }?.deletedAt != nil)
        expectAllVisible(b, [l.inFolder, l.inSub, l.top])
    }

    /// Renaming a recovered folder stamps the name only: a delete made elsewhere still counts.
    @Test func renamingARecoveredFolderClaimsOnlyTheName() throws {
        let l = try library(), s = try opened(l.root)
        try s.repairLibrary()
        try s.renameFolder(l.folder.id, to: "Mine")
        let stamps = s.librarySync.folders[l.folder.id.uuidString]!
        #expect(stamps["name"]! > .zero && stamps.filter { $0.key != "name" }.allSatisfy { $0.value == .zero })
    }

    // MARK: Notebook

    /// Four pages: ink on letter paper with lines, blank (no file), ink, trashed with ink. Closed and saved.
    private func notebook(_ root: URL = syncRoot()) throws
        -> (root: URL, id: UUID, pages: [UUID], trashed: UUID, ink: [UUID: UUID], file: URL) {
        let time = FakeTime(epoch), s = try freshStore(root, now: time.now)
        let folder = try s.createFolder(name: "F")
        let id = try s.createNotebook(title: "Physics", coverColor: .inkBlue, folderID: folder.id).id
        let doc = try s.openNotebook(id)
        let p1 = try doc.addPage(at: 0, paper: .lined, size: .letter).id
        let p3 = try doc.addPage().id, dead = try doc.addPage().id
        var ink: [UUID: UUID] = [:]
        for p in [p1, p3, dead] {
            time.ms += 60_000
            let e = inkStroke(Float(ink.count))
            try doc.apply(.add([e]), to: p)
            ink[p] = e.id
        }
        try doc.removePage(dead)
        doc.checkpoint()
        try doc.save()
        return (root, id, doc.notebook.pages.map(\.id), dead, ink, Layout.notebookFile(doc.packageURL))
    }

    /// The notebook is still in the index (as after damage since the last launch): opening finds the damage.
    private func openDamaged(_ root: URL, _ id: UUID) throws -> LibraryStore {
        let s = try freshStore(root)
        #expect(throws: (any Error).self) { try s.openNotebook(id) }
        #expect(s.damagedNotebookIDs == [id])
        return s
    }

    @Test func aDamagedNotebookIsRebuiltFromItsPages() throws {
        let n = try notebook(), garbage = Data("garbage".utf8)
        try garbage.write(to: n.file)
        let s = try openDamaged(n.root, n.id)
        #expect(s.unreadableNotice == "1 notebook couldn't be read. Its files are kept.")
        #expect(try Data(contentsOf: n.file) == garbage)

        let report = try s.repairNotebook(n.id)
        #expect(report == NotebookRepair(title: "Physics", unreadablePages: 0, guessedPages: true))
        #expect(s.damagedNotebookIDs.isEmpty && s.unreadableNotice == nil)
        let kept = try setAside(n.file.deletingLastPathComponent(), "notebook")
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: kept[0]) == garbage)

        let doc = try freshStore(n.root).openNotebook(n.id)
        try checkInvariants(doc)
        // The title and cover come from the index, the order from the ink's dates; every page with a file is there.
        #expect(doc.notebook.title == "Physics" && doc.notebook.coverColor == .inkBlue && doc.notebook.folderIDs.count == 1)
        #expect(doc.notebook.pages.map(\.id) == [n.pages[0], n.pages[2], n.trashed])
        for (page, stroke) in n.ink { #expect(try doc.content(for: page).elements.map(\.id) == [stroke]) }
        // Size and paper come from the page's history.
        #expect(doc.notebook.pages[0].size == .letter && doc.notebook.pages[0].paper == .lined)
        // It is a normal notebook again.
        try doc.apply(.add([inkStroke(9)]), to: n.pages[0])
        try doc.save()
        #expect(try freshStore(n.root).openNotebook(n.id).content(for: n.pages[0]).elements.count == 2)
    }

    @Test func aDamagedNotebookLeftOutOfTheIndexIsRepairedToo() throws {
        let n = try notebook()
        try Data(count: 200).write(to: n.file)
        removeIndex(n.root)
        for _ in 0..<2 {   // the index is rebuilt, then used
            let s = try freshStore(n.root)
            #expect(s.unreadableNotebookIDs == [n.id] && s.damagedNotebookIDs == [n.id])
        }
        let s = try freshStore(n.root)
        #expect(try s.repairNotebook(n.id).title == "Recovered Notebook")
        #expect(s.unreadableNotebookIDs.isEmpty && s.notebooks.map(\.id) == [n.id])
        #expect(try freshStore(n.root).openNotebook(n.id).notebook.pages.count == 3)
    }

    @Test func oneBadFieldCostsOnlyThatField() throws {
        let n = try notebook(), before = try Layout.readNotebook(n.file.deletingLastPathComponent())
        try edit(n.file) { $0["coverColor"] = "blue"; $0["title"] = 7 }
        removeIndex(n.root)
        let s = try freshStore(n.root)
        #expect(try s.repairNotebook(n.id) == NotebookRepair(title: "Recovered Notebook"))
        let doc = try s.openNotebook(n.id), after = doc.notebook
        try checkInvariants(doc)
        #expect(after.pages == before.pages && after.sync?.pages == before.sync?.pages)
        #expect(after.sync?.trashedPages.map(\.id) == [n.trashed])
        #expect(after.folderIDs == before.folderIDs && after.modifiedAt == before.modifiedAt)
        // Lost values are not claimed as this device's: the server's win.
        #expect(after.sync!.stamps["title"] == nil && after.sync!.stamps["cover"] == nil)
        #expect(after.sync!.stamps["paper"] == before.sync!.stamps["paper"])
    }

    @Test func aNotebookCutOffAnywhereLosesNoPage() throws {
        let n = try notebook(), whole = try Data(contentsOf: n.file), package = n.file.deletingLastPathComponent()
        var best = 0
        for cut in 0..<whole.count where cut % 23 == 0 || cut > whole.count - 5 {
            let (rebuilt, report) = NotebookRebuild.rebuild(n.id, package: package, damaged: whole.prefix(cut), summary: nil, addPDFPages: true)
            #expect(report.guessedPages && report.unreadablePages == 0)
            let doc = NotebookDocument(packageURL: package, notebook: rebuilt, onSave: { _ in })
            try checkInvariants(doc, "cut at \(cut)")
            let all = Set(rebuilt.sync!.pages.keys)
            #expect(all.isSuperset(of: n.ink.keys), "cut at \(cut)")
            #expect(Set(rebuilt.pages.map(\.id)).isSuperset(of: [n.pages[0], n.pages[2]]))
            // The order the file still names, else the order they were written in.
            let known = rebuilt.pages.map(\.id).filter(n.pages.contains)
            #expect(known.filter { $0 != n.pages[1] } == [n.pages[0], n.pages[2]])
            if known == n.pages { best += 1 }
            #expect(try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(rebuilt)) == rebuilt)
        }
        #expect(best > 0)
    }

    /// The pages of an import are written within one millisecond.
    @Test func pagesWrittenAtTheSameTimeKeepTheirOrder() throws {
        let time = FakeTime(epoch), s = try freshStore(syncRoot(), now: time.now)
        let doc = try s.newNotebook("Import").doc
        for _ in 0..<7 { _ = try doc.addPage() }
        let pages = doc.notebook.pages.map(\.id)
        for p in pages { try doc.apply(.add([inkStroke()]), to: p) }
        try doc.save()
        let rebuilt = NotebookRebuild.rebuild(doc.notebook.id, package: doc.packageURL, damaged: nil, summary: nil, addPDFPages: true).notebook
        #expect(rebuilt.pages.map(\.id) == pages)
    }

    @Test func anEmptyOrMissingNotebookFileIsRebuilt() throws {
        for missing in [false, true] {
            let n = try notebook()
            if missing { try FileManager.default.removeItem(at: n.file) } else { try Data().write(to: n.file) }
            let s = try openDamaged(n.root, n.id)
            #expect(try s.repairNotebook(n.id).title == "Physics")
            #expect(try s.openNotebook(n.id).notebook.pages.count == 3)
        }
        // A half-made package without pages is left alone.
        let root = syncRoot(), s = try freshStore(root), id = UUID()
        try Layout.createPackage(Layout.package(root, id))
        try s.load()
        #expect(s.unreadableNotebookIDs == [id] && s.damagedNotebookIDs.isEmpty)
        #expect(throws: CocoaError.self) { try s.repairNotebook(id) }
    }

    @Test func aNotebookFromAnotherVersionIsNeverRepaired() throws {
        let n = try notebook()
        for text in [#"{"formatVersion":99,"title":"New"}"#, #"{"formatVersion":99,"title":"Ne"#, #"{"formatVersion":1,"pages":[]}"#] {
            try Data(text.utf8).write(to: n.file)
            removeIndex(n.root)
            let s = try freshStore(n.root)
            #expect(s.unreadableNotebookIDs == [n.id] && s.damagedNotebookIDs.isEmpty)
            #expect(throws: StorageError.self) { try s.repairNotebook(n.id) }
            #expect(try Data(contentsOf: n.file) == Data(text.utf8))
            #expect(try setAside(n.file.deletingLastPathComponent(), "notebook").isEmpty && !s.sync.needsRefetch)
        }
    }

    @Test func aNotebookThatCantBeReadNowIsNeverRepaired() throws {
        let n = try notebook(), before = try Data(contentsOf: n.file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: n.file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: n.file.path) }
        let s = try freshStore(n.root)
        #expect(throws: CocoaError.self) { try s.openNotebook(n.id) }
        #expect(s.damagedNotebookIDs.isEmpty)
        #expect(throws: CocoaError.self) { try s.repairNotebook(n.id) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: n.file.path)
        #expect(try s.repairNotebook(n.id) == NotebookRepair(title: "Physics"))
        #expect(try Data(contentsOf: n.file) == before)
        #expect(try setAside(n.file.deletingLastPathComponent(), "notebook").isEmpty)
    }

    @Test func anInterruptedNotebookRepairCanBeRepeated() throws {
        let n = try notebook(), garbage = Data("garbage".utf8)
        try garbage.write(to: n.file)
        let s = try openDamaged(n.root, n.id)
        s.repairFault = { throw Crash() }
        #expect(throws: Crash.self) { try s.repairNotebook(n.id) }
        #expect(s.damagedNotebookIDs == [n.id])
        #expect(try Data(contentsOf: n.file) == garbage)
        let next = try openDamaged(n.root, n.id)
        #expect(try next.repairNotebook(n.id).title == "Physics")
        #expect(try setAside(n.file.deletingLastPathComponent(), "notebook").count == 1)
        // A second window asks again: it is fine now, nothing happens.
        let fixed = try Data(contentsOf: n.file)
        #expect(try next.repairNotebook(n.id) == NotebookRepair(title: "Physics"))
        #expect(try Data(contentsOf: n.file) == fixed)
    }

    @Test func aDamagedPageIsKeptAndReportedAndAMissingOneIsBlank() throws {
        let n = try notebook(), package = n.file.deletingLastPathComponent()
        let bad = Layout.pageFile(package, n.pages[0]), garbage = Data("not a page".utf8)
        try garbage.write(to: bad)
        try FileManager.default.removeItem(at: Layout.pageFile(package, n.pages[2]))
        try edit(n.file) { $0["coverColor"] = "blue" }
        let s = try openDamaged(n.root, n.id)
        let report = try s.repairNotebook(n.id)
        #expect(report == NotebookRepair(title: "Physics", unreadablePages: 1))
        #expect(NotebookRepair.message([report]) == "“Physics” was repaired. 1 page is damaged and couldn't be read. Its file was kept.")
        let doc = try s.openNotebook(n.id)
        #expect(doc.notebook.pages.map(\.id) == n.pages, "both are still listed, in their place")
        #expect(throws: StorageError.corruptPage(n.pages[0])) { try doc.content(for: n.pages[0]) }
        #expect(try doc.content(for: n.pages[2]).elements.isEmpty)
        try doc.setTitle("Edited")
        try doc.save()
        #expect(try Data(contentsOf: bad) == garbage)

        // Also when nothing else is known about it.
        doc.markDeleted()
        try garbage.write(to: n.file)
        let (rebuilt, second) = NotebookRebuild.rebuild(n.id, package: package, damaged: garbage, summary: nil, addPDFPages: true)
        #expect(second.unreadablePages == 1 && rebuilt.pages.map(\.id).contains(n.pages[0]))
    }

    /// PDF pages without ink have no file. A device that never synced gets them back from the PDF itself.
    @Test func pagesOfAnImportedPDFComeBack() throws {
        let root = syncRoot(), s = try freshStore(root)
        let id = try s.importPDF(data: blankPDF(pages: 3), title: "Slides").id
        let package = Layout.package(root, id), before = try Layout.readNotebook(package)
        let garbage = Data("garbage".utf8)
        let (rebuilt, report) = NotebookRebuild.rebuild(id, package: package, damaged: garbage, summary: s.summary(id), addPDFPages: true)
        #expect(rebuilt.pages.map(\.pdfBacking) == before.pages.map(\.pdfBacking) && rebuilt.pages.map(\.size) == before.pages.map(\.size))
        #expect(report.guessedPages)
        // A synced device gets the real ones from the server. Until then there is one blank page.
        let synced = NotebookRebuild.rebuild(id, package: package, damaged: garbage, summary: nil, addPDFPages: false).notebook
        #expect(synced.pages.count == 1 && synced.pages[0].pdfBacking == nil)
    }

    /// Whatever the repair guessed loses against the other device: title, order, sizes, a trashed page. No ink is lost,
    /// and both end up the same.
    @Test func aRepairedNotebookMergesWithoutUndoingOtherDevices() async throws {
        let n = try notebook(), rb = syncRoot()
        try copyPackage(n.id, from: n.root, to: rb)
        let a = try freshStore(n.root), docA = try a.openNotebook(n.id)
        try docA.setTitle("Physics 2")
        try docA.movePage(from: 2, to: 0)
        try docA.save()

        try Data("garbage".utf8).write(to: Layout.notebookFile(Layout.package(rb, n.id)))
        let b = try freshStore(rb)
        try b.repairNotebook(n.id)
        let docB = try b.openNotebook(n.id)
        #expect(docB.notebook.pages.map(\.id).contains(n.trashed), "a guess: it can't know it was deleted")
        let extra = inkStroke(5)
        try docB.apply(.add([extra]), to: n.pages[0])   // work after the repair
        try docB.save()
        b.sync.markPending(b.allSyncKeys())
        #expect(b.outgoingRecords(for: b.sync.pending).isEmpty)
        b.sync.clearRefetch()

        // B's guesses reach A first, the worst order.
        let fromB = b.outgoingRecords(for: allKeys(docB)).values.compactMap { $0 }
        #expect(await a.applyIncoming(fromB).held.isEmpty)
        #expect(docA.notebook.title == "Physics 2" && docA.notebook.deletedAt == nil)
        #expect(docA.notebook.pages.map(\.id) == [n.pages[2], n.pages[0], n.pages[1]])
        #expect(docA.notebook.pages.first { $0.id == n.pages[0] }?.size == .letter)

        let fromA = a.outgoingRecords(for: allKeys(docA)).values.compactMap { $0 }
        #expect(await b.applyIncoming(fromA).held.isEmpty)
        #expect(try canonicalSnapshot(docA) == canonicalSnapshot(docB))
        try checkInvariants(docA); try checkInvariants(docB)
        #expect(Set(try docB.content(for: n.pages[0]).elements.map(\.id)) == [n.ink[n.pages[0]]!, extra.id])
    }

    @Test func aNotebookFromTheTrashStaysThere() throws {
        let n = try notebook(), s = try freshStore(n.root)
        try s.trashNotebook(n.id)
        try Data("garbage".utf8).write(to: n.file)
        try s.repairNotebook(n.id)
        #expect(s.trashedNotebooks.map(\.id) == [n.id] && s.notebooks.isEmpty)
        try s.restoreNotebook(n.id)
        #expect(s.notebooks.map(\.id) == [n.id])
    }

    @Test func whatTheUserIsTold() {
        #expect(NotebookRepair.message([NotebookRepair(title: "A")]) == "“A” was repaired.")
        #expect(NotebookRepair.message([NotebookRepair(title: "A", unreadablePages: 2, guessedPages: true), NotebookRepair(title: "B", unreadablePages: 1)])
            == "2 notebooks were repaired. 3 pages are damaged and couldn't be read. Their files were kept. Check the order of the pages. Deleted pages may be back.")
        #expect(LibraryRepair().message == "Your folders and tags were repaired.")
        #expect(LibraryRepair(incomplete: true).message == "Your folders and tags were repaired. Some may be missing.")
        #expect(LibraryProblem.damaged.message != LibraryProblem.unavailable.message)
    }
}
