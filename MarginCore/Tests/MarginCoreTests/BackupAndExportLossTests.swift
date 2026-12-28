import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Ways notes could get lost on their way out of the library and back: backup, export, restore, repair, duplicate.

private var fm: FileManager { .default }

private func folder(_ prefix: String = "MarginNoteLoss") throws -> URL {
    let url = testTempURL(prefix)
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// The elements without their ids, which a copy changes.
private func values(_ elements: [CanvasElement]) -> [String] {
    elements.map { e in
        switch e {
        case .stroke(let s):
            let numbers = [s.width] + s.points.flatMap { [$0.x, $0.y, $0.pressure, $0.altitude, $0.azimuth, $0.timeOffset] }
            return "\(s.tool) \(s.penStyle) \(s.lineStyle) \(s.color) \(s.startedAt.map { ($0.timeIntervalSince1970 * 1000).rounded() } ?? -1) "
                + numbers.map { $0.isNaN ? "NaN" : String($0.bitPattern) }.joined(separator: ",")
        case .text(let t): return "\(t.frame) \(t.text.debugDescription) \(t.fontSize) \(t.color) \(String(describing: t.fillColor)) \(t.runs)"
        case .image(let i): return "\(i.frame) \(i.assetID)"
        }
    }
}

@MainActor struct BackupAndExportLossTests {
    // MARK: Backup

    /// A file name holds 255 bytes, and 100 characters of Chinese are 300.
    @Test(arguments: ["漢", "👨‍👩‍👧‍👦", "é", "a"]) func aDocumentWithALongTitleIsBackedUp(_ character: String) async throws {
        let store = try freshStore(), title = String(repeating: character, count: 100), place = try folder()
        let doc = try store.newNotebook(title).doc
        try doc.type("Kept")
        _ = try store.createNotebook(title: title, coverColor: .black)   // the same name again
        _ = try store.createNotebook(title: "Other", coverColor: .black)
        let entry = try await BackupStore.make(from: store, at: place)
        #expect(entry.problems.isEmpty && entry.documents == 3, "\(entry.problems)")
        let restored = try await BackupStore.restore(entry, from: place, into: store)
        #expect(restored.restored == 3 && store.notebooks.count { $0.title == title } == 4)
    }

    /// Where a path ends at the character 0, "<folder>/\0.marginexport" is the folder itself. That is always there, so
    /// looking for a free name would never end.
    @Test(arguments: ["\u{0}", "A\u{0}B", "\u{0}\u{0}", "Line\nbreak", "\u{1}\u{1F}\u{7F}"]) func aTitleWithControlCharactersGetsAUsableFileName(_ title: String) throws {
        let place = try folder(), names = [NotebookExporter.freeName(for: title, in: place).lastPathComponent, ExportFileName.clean(title)]
        for name in names { #expect(!name.unicodeScalars.contains { $0.properties.generalCategory == .control } && !name.contains("%"), "\(name.debugDescription)") }
    }

    @Test func aBackupWithoutTheFoldersAndTagsSaysSo() async throws {
        let place = try folder(), first = try freshStore()
        let home = try first.createFolder(name: "School"), tag = try first.createTag(name: "Exam")
        let id = try first.createNotebook(title: "A", coverColor: .black, folderID: home.id).id
        try first.setTags(id, [tag.id])
        let good = try await BackupStore.make(from: first, at: place, now: Date(timeIntervalSince1970: 1_797_000_000), device: "me")
        #expect(good.problems.isEmpty)

        try Data("damaged".utf8).write(to: first.rootURL.appending(path: "library.json"))
        let store = LibraryStore(rootURL: first.rootURL)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(store.notebooks.count == 1)
        var last = good
        for day in 1...3 {
            last = try await BackupStore.make(from: store, at: place, now: Date(timeIntervalSince1970: 1_797_000_000 + Double(day) * 86_400), device: "me")
            await BackupStore.prune(in: place, device: "me", keep: 2, made: last.folderName)
        }
        #expect(!last.problems.isEmpty, "a backup without folders and tags isn't complete")
        #expect(BackupStore.list(in: place).contains { $0.id == good.id }, "the only backup that has them stays")
    }

    @Test func aPageTagTakenOffIsAChangeForTheBackup() async throws {
        let store = try freshStore(), tag = try store.createTag(name: "Exam")
        let (doc, page) = try store.newNotebook()
        try doc.setTags([tag.id], forPage: page)
        try doc.save()
        let before = BackupSchedule.stamp(of: store)
        try await Task.sleep(for: .milliseconds(30))   // Linux dates files in steps of up to 10 ms
        try doc.setTags([], forPage: page)
        try doc.save()
        #expect(BackupSchedule.stamp(of: store) != before)
    }

    /// Ink from another device can arrive after its page: a backup made in between lacks it.
    @Test func inkThatArrivesAfterABackupIsAChangeForTheNext() async throws {
        let (sa, a, sb, b, page) = try twoDevices()
        try b.save()
        try a.apply(.add([inkStroke(1)]), to: page)
        try a.save()
        let records = try sendAll(sa, sa.sync.pending)
        let ink = records.filter { $0.key.kind == .inkChunk }
        #expect(!ink.isEmpty && ink.count < records.count)
        _ = await sb.applyIncoming(records.filter { $0.key.kind != .inkChunk })
        let before = BackupSchedule.stamp(of: sb)
        try await Task.sleep(for: .milliseconds(30))
        _ = await sb.applyIncoming(ink)
        #expect(try b.content(for: page).elements.count == 1)
        #expect(BackupSchedule.stamp(of: sb) != before)
    }

    // MARK: Restore

    /// A PDF page can be larger than PDF's own limit of 14,400 points (a poster, a CAD plan), and Margin opens it.
    @Test func aVeryLargePageSurvivesABackup() async throws {
        let store = try freshStore(), place = try folder()
        let doc = try store.openNotebook(store.createNotebook(title: "Plan", pageSize: PageSize(width: 20_000, height: 15_000), coverColor: .black).id)
        try doc.type("Kept")
        let entry = try await BackupStore.make(from: store, at: place)
        #expect(entry.problems.isEmpty)
        let restored = try await BackupStore.restore(entry, from: place, into: store)
        #expect(restored.restored == 1 && restored.failed.isEmpty, "\(restored)")
    }

    @Test(arguments: ["pages/2.json", "cards.json", "audio.json"], [true, false])
    func oneDamagedFileInABackupCostsOnlyWhatItHeld(_ file: String, missing: Bool) async throws {
        let store = try freshStore(), place = try folder()
        let doc = try store.inkedNotebook("Biology", pages: 3), id = doc.notebook.id
        try store.addCards([Card(front: "ATP", back: "Energy")], to: id)
        let audio = place.appending(path: "a.m4a")
        try Data("sound".utf8).write(to: audio)
        try store.addRecording(notebookID: id, fileAt: audio, startedAt: .now, duration: 5)
        let entry = try await BackupStore.make(from: store, at: place)
        let damaged = place.appending(path: "\(entry.folderName)/Biology.marginexport/\(file)")
        let whole = try Data(contentsOf: damaged)
        if missing { try fm.removeItem(at: damaged) } else { try whole.prefix(whole.count / 2).write(to: damaged) }
        if missing && file != "pages/2.json" { return }   // an optional file: nobody can know it was there

        let fresh = try freshStore()
        let result = try await BackupStore.restore(entry, from: place, into: fresh)
        #expect(result.restored == 1 && !result.warnings.isEmpty, "\(result)")
        let copy = try fresh.openNotebook(try #require(fresh.notebooks.first).id)
        #expect(copy.notebook.pages.count == 3)
        #expect(try copy.content(for: copy.notebook.pages[0].id).elements.count == 1)
        #expect(try copy.content(for: copy.notebook.pages[2].id).elements.count == 1)
        #expect(try fresh.cards(in: copy.notebook.id).count == (file == "cards.json" ? 0 : 1))
        #expect(try fresh.recordings(in: copy.notebook.id).count == (file == "audio.json" ? 0 : 1))
    }

    /// One wrong character in a value, in a file that can still be read, costs that value at most.
    @Test(arguments: ["createdAt", "due", "startedAt", "color"]) func oneDamagedValueInABackupCostsOnlyThatValue(_ key: String) async throws {
        let store = try freshStore(), place = try folder(), (doc, page) = try store.newNotebook("Biology")
        try doc.apply(.add([inkStroke(), inkStroke(9)]), to: page)
        try doc.save()
        let id = doc.notebook.id
        try store.addCards([Card(front: "ATP", back: "Energy")], to: id)
        let audio = place.appending(path: "a.m4a")
        try Data("sound".utf8).write(to: audio)
        try store.addRecording(notebookID: id, fileAt: audio, startedAt: .now, duration: 5)
        let entry = try await BackupStore.make(from: store, at: place)
        let file = place.appending(path: "\(entry.folderName)/Biology.marginexport/\(["color": "pages/1.json", "startedAt": "audio.json"][key] ?? "cards.json")")
        var text = try String(contentsOf: file, encoding: .utf8)
        let value = try #require(text.range(of: #""\#(key)"\s*:\s*""#, options: .regularExpression))
        text.replaceSubrange(value.upperBound..<text.index(after: value.upperBound), with: "x")
        try Data(text.utf8).write(to: file)

        let fresh = try freshStore()
        let result = try await BackupStore.restore(entry, from: place, into: fresh)
        #expect(result.restored == 1 && result.warnings.count == 1, "\(result)")
        let copy = try fresh.openNotebook(try #require(fresh.notebooks.first).id)
        #expect(try copy.content(for: copy.notebook.pages[0].id).elements.count == (key == "color" ? 1 : 2))
        #expect(try fresh.cards(in: copy.notebook.id).map(\.card.back) == ["Energy"])
        #expect(try fresh.recordings(in: copy.notebook.id).count == 1)
        guard key != "startedAt" else { return }   // one file by hand: the recording is left out
        await #expect(throws: ExportError.self) {
            _ = try await freshStore().importBundle(at: place.appending(path: "\(entry.folderName)/Biology.marginexport"))
        }
    }

    @Test(arguments: [true, false]) func aDocumentWhoseOnlyPageIsLostKeepsItsFlashcards(hasCards: Bool) async throws {
        let store = try freshStore(), place = try folder(), id = try store.newNotebook("Biology").doc.notebook.id
        if hasCards { try store.addCards([Card(front: "ATP", back: "Energy")], to: id) }
        let entry = try await BackupStore.make(from: store, at: place)
        try Data("{".utf8).write(to: place.appending(path: "\(entry.folderName)/Biology.marginexport/pages/1.json"))
        let fresh = try freshStore()
        let result = try await BackupStore.restore(entry, from: place, into: fresh)
        #expect(result.restored == (hasCards ? 1 : 0) && result.failed.count == (hasCards ? 0 : 1), "\(result)")
        if hasCards { #expect(try fresh.cards(in: try #require(fresh.notebooks.first).id).count == 1) }
    }

    @Test func wordsEditedOnACardThatWasDeletedMeanwhileStay() throws {
        let store = try freshStore(), id = try store.newNotebook().doc.notebook.id
        var card = Card(front: "ATP")
        try store.addCards([card], to: id)
        try store.deleteCard(card.id, in: id)
        card.back = "Energy"
        try store.updateCard(card, in: id)
        #expect(try store.cards(in: id).map(\.card.back) == ["Energy"])
    }

    /// The file is there and Margin can't tell what it was, only that it isn't what was exported.
    @Test func aPhotoThatChangedInTheBackupIsNamed() async throws {
        let store = try freshStore(), place = try folder(), (doc, page) = try store.newNotebook("Album")
        let photo = try doc.addAsset(Data("photo".utf8), kind: .image).id
        try doc.apply(.add([.image(ImageElement(frame: CGRect(x: 1, y: 2, width: 3, height: 4), assetID: photo))]), to: page)
        let entry = try await BackupStore.make(from: store, at: place)
        let good = try await BackupStore.restore(entry, from: place, into: freshStore())
        #expect(good.warnings.isEmpty)
        try Data("phot\0".utf8).write(to: place.appending(path: "\(entry.folderName)/Album.marginexport/assets/\(photo)"))
        let result = try await BackupStore.restore(entry, from: place, into: freshStore())
        #expect(result.restored == 1 && result.warnings.count == 1, "\(result)")
    }

    /// The start of a stroke is what replays it with its recording. Each export took a millisecond off most of them.
    @Test func datesKeepTheirMillisecond() throws {
        for ms in 1_797_000_000_000..<1_797_000_001_000 as Range<Int> {
            let date = Date(timeIntervalSince1970: Double(ms) / 1000)
            let back = try #require(ExportFormat.date(ExportFormat.date(date)))
            #expect(Int((back.timeIntervalSince1970 * 1000).rounded()) == ms)
        }
    }

    // MARK: Random documents

    @Test func randomDocumentsComeBackWithEveryField() async throws {
        let store = try freshStore(), place = try folder()
        for seed in 0..<15 as Range<UInt64> {
            var rng = SplitMix64(seed: 100 + seed)
            func pick<T>(_ all: [T]) -> T { all.randomElement(using: &rng)! }
            func n(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &rng) }
            func odd() -> Float { pick([0, -0, 1, .nan, .infinity, -.infinity, 1e30, -1e-30, .leastNonzeroMagnitude, .greatestFiniteMagnitude, Float(n(-900...900))]) }
            func color() -> ColorRGBA { ColorRGBA(r: .random(in: 0...255, using: &rng), g: .random(in: 0...255, using: &rng), b: .random(in: 0...255, using: &rng), a: .random(in: 0...255, using: &rng)) }
            let titles = ["", " ", "…", "👩🏽‍🔬 Lab", "a/b:c\\d", ".hidden", "Line\nbreak", "\u{202E}rtl", "\u{0}", "CON", "x.marginexport", String(repeating: "e\u{301}", count: 90)]
            let title = pick(titles)
            let doc = try store.openNotebook(store.createNotebook(title: title, paper: PaperStyle(pattern: pick(PaperStyle.Pattern.allCases), spacing: n(1...90), lineColor: color(), backgroundColor: color()),
                                                                  pageSize: PageSize(width: n(1...3000), height: n(1...3000)), coverColor: color()).id)
            let id = doc.notebook.id
            let tags = try (0..<2).map { try store.createOrFindTag(name: "T\($0) \(seed % 3)").tag.id }
            try store.setTags(id, Set(tags.filter { _ in Bool.random(using: &rng) }))
            try store.setFavorite(id, .random(using: &rng))
            for _ in 0..<Int.random(in: 0...4, using: &rng) {
                let ref: PDFPageRef? = Bool.random(using: &rng) ? PDFPageRef(assetID: try doc.addAsset(Data("%PDF \(Int.random(in: 0...2, using: &rng))".utf8), kind: .pdf).id, pageIndex: .random(in: 0...9, using: &rng), rotation: .random(in: 0...3, using: &rng)) : nil
                var page = PageInfo(size: PageSize(width: n(1...14_400), height: n(1...14_400)), paper: PaperStyle(pattern: pick(PaperStyle.Pattern.allCases), spacing: n(0...100)), pdfBacking: ref)
                page.bookmark = pick([nil, "", "Kapitel 1 \u{1F4D6}"])
                page.tagIDs = Set(tags.filter { _ in Bool.random(using: &rng) })
                try doc.appendImportedPages([(page, nil)])
            }
            let pages = doc.notebook.pages.map(\.id)
            for page in pages {
                try doc.setLinks((0..<Int.random(in: 0...2, using: &rng)).map { _ in
                    PageLink(rect: CGRect(x: n(-9...900), y: n(0...900), width: n(0...90), height: n(0...90)),
                             target: LinkTarget(notebookID: pick([id, UUID()]), pageID: pick([nil, pick(pages)]), rect: pick([nil, CGRect(x: 1.1, y: 2, width: 3, height: 4)])))
                }, forPage: page)
                var elements: [CanvasElement] = []
                for _ in 0..<Int.random(in: 0...6, using: &rng) {
                    switch Int.random(in: 0...3, using: &rng) {
                    case 0, 1:
                        elements.append(.stroke(Stroke(tool: pick(InkTool.allCases), color: color(), width: pick([odd(), 2.3]),
                            points: (0..<Int.random(in: 0...5, using: &rng)).map { _ in StrokePoint(x: odd(), y: odd(), pressure: odd(), altitude: odd(), azimuth: odd(), timeOffset: odd()) },
                            penStyle: pick(PenStyle.allCases), lineStyle: pick(LineStyle.allCases),
                            startedAt: pick([nil, Date(timeIntervalSince1970: (n(-1e9...4e9) * 1000).rounded() / 1000)]))))
                    case 2:
                        let text = pick(["", "a", "👩🏽‍🔬 and more\u{0}\n\u{FEFF}\u{2028}end", "• list\n\ttab \"quoted\" \\ /"])
                        elements.append(.text(TextElement(frame: CGRect(x: n(-1e6...1e6), y: n(-9...9), width: n(0...900), height: n(0...900)), text: text, fontSize: pick([0, 17.25, 1e5]), color: color(),
                            fillColor: pick([nil, color()]), runs: (0..<3).map { _ in
                                TextRun(start: .random(in: -2...20, using: &rng), length: .random(in: -1...20, using: &rng), bold: .random(using: &rng), italic: .random(using: &rng), underline: .random(using: &rng),
                                        strikethrough: .random(using: &rng), font: pick([nil, "Georgia"]), fontSize: pick([nil, 0, 11.5]), color: pick([nil, color()]), highlight: pick([nil, color()]), align: pick([nil] + TextAlign.allCases))
                            })))
                    default:
                        let asset = try doc.addAsset(Data("image \(Int.random(in: 0...3, using: &rng))".utf8), kind: .image).id
                        elements.append(.image(ImageElement(frame: CGRect(x: 0.1, y: 0.2, width: n(0...900), height: 0.3), assetID: asset)))
                    }
                }
                try doc.apply(.add(elements), to: page)
            }
            try store.addCards([Card(front: "", back: "\n", source: pick([nil, CardSource(pageID: pick(pages)), CardSource(pageID: pick(pages), rect: CGRect(x: 1, y: 2, width: 3, height: 4)), CardSource(pageID: UUID())]))], to: id)
            let bundle: URL
            do { bundle = try await NotebookExporter.exportBundle(try store.exportSource(id), into: place) } catch {
                Issue.record("seed \(seed) \(title.debugDescription): export \(error)"); continue
            }
            let copy: NotebookDocument
            do { copy = try store.openNotebook(try await store.importBundle(at: bundle).notebook.id) } catch {
                Issue.record("seed \(seed) \(title.debugDescription): import \(error)"); continue
            }
            let a = doc.notebook, b = copy.notebook
            #expect(a.title == b.title && a.coverColor == b.coverColor && a.isFavorite == b.isFavorite && a.tagIDs == b.tagIDs)
            #expect(a.defaultPaper == b.defaultPaper && a.defaultPageSize == b.defaultPageSize && a.pages.count == b.pages.count)
            let newID = Dictionary(uniqueKeysWithValues: zip(a.pages.map(\.id), b.pages.map(\.id)))
            for (p, q) in zip(a.pages, b.pages) {
                #expect(p.size == q.size && p.paper == q.paper && p.pdfBacking == q.pdfBacking && p.tagIDs == q.tagIDs && p.bookmark == q.bookmark, "seed \(seed)")
                let wanted = p.links.map { l in "\(l.rect) \(l.target.notebookID == a.id ? b.id : l.target.notebookID) \(String(describing: l.target.notebookID == a.id ? l.target.pageID.map { newID[$0]! } : l.target.pageID)) \(String(describing: l.target.rect))" }
                #expect(wanted.sorted() == q.links.map { l in "\(l.rect) \(l.target.notebookID) \(String(describing: l.target.pageID)) \(String(describing: l.target.rect))" }.sorted(), "seed \(seed)")
                let was = try values(doc.content(for: p.id).elements), now = try values(copy.content(for: q.id).elements)
            #expect(was == now, "seed \(seed) \(zip(was, now).filter { $0 != $1 }.prefix(1))")
            }
            let c = try store.cards(in: a.id)[0].card, d = try store.cards(in: b.id)[0].card
            #expect(c.front == d.front && c.back == d.back && c.source.flatMap { newID[$0.pageID] } == d.source?.pageID && (d.source == nil || c.source?.rect == d.source?.rect))
            // Again: a second copy is the same as the first.
            let bundle2 = try await NotebookExporter.exportBundle(try store.exportSource(b.id), into: place)
            let again = try store.openNotebook(try await store.importBundle(at: bundle2).notebook.id)
            for (p, q) in zip(b.pages, again.notebook.pages) { #expect(try values(copy.content(for: p.id).elements) == values(again.content(for: q.id).elements), "seed \(seed)") }
        }
    }

    // MARK: Duplicate and send

    @Test func aDuplicateKeepsBookmarksTagsAndLinks() throws {
        let store = try freshStore(), doc = try store.inkedNotebook("Thesis", pages: 3), tag = try store.createTag(name: "Exam")
        let p = doc.notebook.pages.map(\.id), elsewhere = LinkTarget(notebookID: UUID(), pageID: UUID())
        try doc.setBookmark("Start", forPage: p[0])
        try doc.setTags([tag.id], forPage: p[1])
        try doc.setLinks([PageLink(rect: CGRect(x: 1, y: 2, width: 30, height: 40), target: LinkTarget(notebookID: doc.notebook.id, pageID: p[2])),
                          PageLink(rect: CGRect(x: 1, y: 2, width: 30, height: 40), target: elsewhere)], forPage: p[0])
        for recovering in [false, true] {
            let copy = try store.openNotebook(store.duplicateNotebook(doc.notebook.id, recovering: recovering).id), q = copy.notebook.pages
            #expect(q[0].bookmark == "Start" && q[1].tagIDs == [tag.id], "recovering: \(recovering)")
            #expect(Set(q[0].links.map(\.target)) == [LinkTarget(notebookID: copy.notebook.id, pageID: q[2].id), elsewhere], "recovering: \(recovering)")
            try checkInvariants(copy, "duplicate")
        }
    }

    /// `sendPages` says nothing changes when it throws; a full disk stops it at the save of the target.
    @Test func pagesThatCouldntBeSavedInTheOtherNotebookArentLeftThere() async throws {
        let store = try freshStore(), from = try store.inkedNotebook("From", pages: 2), to = try store.inkedNotebook("To", pages: 1)
        let file = try DamagedFile.blocked(Layout.notebookFile(to.packageURL))
        await #expect(throws: (any Error).self) { try await from.sendPages([from.notebook.pages[0].id], to: to, moving: true) }
        try file.repair()
        #expect(from.notebook.pages.count == 2)
        #expect(to.notebook.pages.count == 1)
        try store.saveAll()
        let again = try freshStore(store.rootURL)
        #expect(try again.openNotebook(to.notebook.id).notebook.pages.count == 1)
        #expect(try again.openNotebook(from.notebook.id).notebook.pages.count == 2)
    }

    // MARK: Repair

    /// Every bit pattern at every byte would take hours: some at each.
    @Test func aByteWrongAnywhereInANotebookFileLosesNoPage() throws {
        let store = try freshStore(), doc = try store.inkedNotebook("Physics", pages: 4), id = doc.notebook.id
        let pages = doc.notebook.pages.map(\.id)
        try doc.removePage(pages[2])
        try doc.save()
        let live = doc.notebook.pages.map(\.id), package = doc.packageURL, file = Layout.notebookFile(package), whole = try Data(contentsOf: file)
        for i in stride(from: 0, to: whole.count, by: 5) {
            for value in [UInt8(0), whole[i] ^ 1, UInt8(ascii: "\"")] where value != whole[i] {
                var damaged = whole
                damaged[i] = value
                let n: Notebook
                var repaired = false
                do {
                    let url = file
                    let version = try Layout.decodeVersion([String: JSONValue].self, damaged, from: url)["formatVersion"]
                    guard version == .int(Int64(Notebook.currentFormatVersion)) || version == nil else { continue }
                    n = try Layout.decode(Notebook.self, damaged, from: url)
                } catch {
                    repaired = true
                    n = NotebookRebuild.rebuild(id, package: package, damaged: damaged, summary: nil, addPDFPages: true).notebook
                }
                let have = Set(n.pages.map(\.id)), all = have.union(n.sync?.trashedPages.map(\.id) ?? [])
                if repaired { #expect(all.isSuperset(of: pages) && have.isSuperset(of: live), "byte \(i) -> \(value)") }
            }
        }
    }

    @Test func aByteWrongAnywhereInTheLibraryFileHidesNoNotebook() throws {
        let first = try freshStore(), root = first.rootURL
        let folders = try ["A", "B", "C"].map { try first.createFolder(name: $0) }, tag = try first.createTag(name: "T")
        try first.createSmartFolder(name: "S", query: LibraryQuery(rules: [.favorite(true)]))
        for f in folders { try first.setTags(try first.createNotebook(title: f.name, coverColor: .black, folderID: f.id).id, [tag.id]) }
        let file = first.libraryURL, whole = try Data(contentsOf: file)
        for i in stride(from: 0, to: whole.count, by: 11) {
            for value in [UInt8(0), whole[i] ^ 1, UInt8(ascii: "\"")] where value != whole[i] {
                var damaged = whole
                damaged[i] = value
                try damaged.write(to: file)
                let store = LibraryStore(rootURL: root)
                do { try store.load() } catch {
                    guard store.libraryProblem == .damaged else { continue }
                    try store.repairLibrary()
                }
                for s in store.notebooks {
                    #expect(store.folders.contains { s.folderIDs.contains($0.id) } || store.notebooks(inFolder: nil).contains { $0.id == s.id }, "byte \(i) -> \(value): \(s.title)")
                }
                #expect(store.notebooks.count == 3)
                try whole.write(to: file)
            }
        }
    }

    // MARK: Several things at once

    /// Library actions on documents that are open with unsaved ink, against a plain model, then a relaunch.
    @Test func libraryActionsBesideUnsavedInkLoseNothing() async throws {
        struct Model: Equatable { var title: String, folders: Set<UUID>, tags: Set<UUID>, favorite: Bool, trashed: Bool, pages: [[Float]], cards: Int }
        for seed in 0..<8 as Range<UInt64> {
            var rng = SplitMix64(seed: 7000 + seed), log: [String] = []
            var store = try freshStore(), open: [UUID: NotebookDocument] = [:], model: [UUID: Model] = [:]
            var folders: [UUID] = [], tags: [UUID] = [], x: Float = 1
            func shown(_ id: UUID) throws -> Model {
                let doc = try store.openNotebook(id, touch: false), n = doc.notebook
                return Model(title: n.title, folders: n.folderIDs, tags: n.tagIDs, favorite: n.isFavorite, trashed: n.deletedAt != nil,
                             pages: try n.pages.map { try doc.content(for: $0.id).elements.compactMap { if case .stroke(let s) = $0 { s.points[0].x } else { nil } } },
                             cards: try store.cards(in: id).count)
            }
            for step in 0..<60 {
                let live = model.filter { !$0.value.trashed }.keys.sorted(by: UUID.precedes), all = model.keys.sorted(by: UUID.precedes)
                let action = Int.random(in: 0...17, using: &rng)
                log.append("\(step):\(action)")
                if live.isEmpty || action == 0 {
                    let title = "N\(step)", id = try store.createNotebook(title: title, coverColor: .black, folderID: folders.randomElement(using: &rng)).id
                    let n = try store.openNotebook(id).notebook
                    model[id] = Model(title: title, folders: n.folderIDs, tags: [], favorite: false, trashed: false, pages: [[]], cards: 0)
                    continue
                }
                let id = live.randomElement(using: &rng)!
                func doc(_ id: UUID) throws -> NotebookDocument {
                    if let d = open[id] { return d }
                    let d = try store.openNotebook(id); open[id] = d; return d
                }
                switch action {
                case 1...4:
                    let d = try doc(id), i = Int.random(in: 0..<d.notebook.pages.count, using: &rng)
                    x += 1
                    try d.apply(.add([inkStroke(x)]), to: d.notebook.pages[i].id)
                    model[id]!.pages[i].append(x)
                case 5: try doc(id).addPage(); model[id]!.pages.append([])
                case 6: if folders.count < 5 { folders.append(try store.createFolder(name: "F\(step)", parent: folders.randomElement(using: &rng)).id) }
                case 7: if tags.count < 5 { tags.append(try store.createTag(name: "T\(step)").id) }
                case 8: let to = Set(folders.filter { _ in Bool.random(using: &rng) }); try store.moveNotebook(id, toFolders: to); model[id]!.folders = to
                case 9: let to = Set(tags.filter { _ in Bool.random(using: &rng) }); try store.setTags(id, to); model[id]!.tags = to
                case 10: try store.trashNotebook(id); model[id]!.trashed = true; if Bool.random(using: &rng) { open[id] = nil }
                case 11:
                    if let t = all.first(where: { model[$0]!.trashed }) { try store.restoreNotebook(t); model[t]!.trashed = false }
                case 12:
                    let copy = try store.duplicateNotebook(id).id
                    model[copy] = model[id]; model[copy]!.title += " Copy"; model[copy]!.favorite = false
                case 13:
                    let to = live.randomElement(using: &rng)!
                    if to != id, model[id]!.pages.count > 1 {
                        let from = try doc(id), target = try doc(to), i = Int.random(in: 0..<from.notebook.pages.count, using: &rng), moving = Bool.random(using: &rng)
                        try await from.sendPages([from.notebook.pages[i].id], to: target, moving: moving)
                        model[to]!.pages.append(model[id]!.pages[i])
                        if moving { model[id]!.pages.remove(at: i) }
                    }
                case 14:
                    if let f = folders.randomElement(using: &rng) {
                        var gone: Set<UUID> = [f]
                        while true { let more = store.folders.filter { gone.contains($0.parentID ?? UUID()) }.map(\.id); if gone.isSuperset(of: more) { break }; gone.formUnion(more) }
                        try store.deleteFolder(f)
                        folders.removeAll(where: gone.contains)
                        for k in model.keys { model[k]!.folders.subtract(gone) }
                    }
                case 15:
                    if let t = tags.randomElement(using: &rng) { try store.deleteTag(t); tags.removeAll { $0 == t }; for k in model.keys { model[k]!.tags.remove(t) } }
                case 16:
                    if let t = all.first(where: { model[$0]!.trashed }) { try store.purgeNotebook(t); model[t] = nil; open[t] = nil }
                default:
                    try store.addCards([Card(front: "c")], to: id); model[id]!.cards += 1
                    try store.setFavorite(id, true); model[id]!.favorite = true
                    open[id] = nil
                }
            }
            for (id, want) in model { #expect(try shown(id) == want, "seed \(seed) before relaunch \(log)") }
            try store.saveAll()
            open = [:]
            store = try freshStore(store.rootURL)
            #expect(Set(store.notebooks.map(\.id) + store.trashedNotebooks.map(\.id)) == Set(model.keys))
            for (id, want) in model { #expect(try shown(id) == want, "seed \(seed) after relaunch \(log)") }
        }
    }

    // MARK: Side files

    @Test func aDamagedSideFileIsNeverOverwritten() throws {
        let store = try freshStore(), id = try store.newNotebook().doc.notebook.id
        try store.addCards([Card(front: "one"), Card(front: "two")], to: id)
        let file = Layout.package(store.rootURL, id).appending(path: CardState.fileName), whole = try Data(contentsOf: file)
        for cut in 0..<whole.count {
            try whole.prefix(cut).write(to: file)
            #expect(throws: (any Error).self, "cut at \(cut)") { try store.addCards([Card(front: "three")], to: id) }
            #expect(try Data(contentsOf: file) == whole.prefix(cut))
        }
    }
}
