import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

@Suite(.serialized)
@MainActor
struct StoragePerfTests {
    /// The codec stores a tool, pen style or alignment as its place in a table. A new one without a place would stop the
    /// app at the next save; here it stops the tests.
    @Test func everyToolPenStyleAndAlignmentHasItsPlaceInAPageFile() throws {
        var elements: [CanvasElement] = []
        for tool in InkTool.allCases {
            for style in PenStyle.allCases {
                elements.append(.stroke(Stroke(tool: tool, color: .black, width: 2, points: [StrokePoint(x: 1, y: 2)], penStyle: style)))
            }
        }
        let runs = TextAlign.allCases.enumerated().map { TextRun(start: $0.offset, length: 1, align: $0.element) }
        elements.append(.text(TextElement(frame: CGRect(x: 0, y: 0, width: 100, height: 20), text: "abcdefgh", runs: runs)))
        let page = UUID()
        #expect(try PageCodec.decode(PageCodec.encode(PageContent(pageID: page, elements: elements)), pageID: page).elements == elements)
    }

    @Test func pageCodecRoundTripsAllElementTypesAndSyncMeta() throws {
        let pageID = UUID()
        let stroke1 = Stroke(
            tool: .pen, color: .inkBlue, width: 3.5,
            points: [
                StrokePoint(x: 10, y: 20, pressure: 0.3, altitude: 1.2, azimuth: 0.4, timeOffset: 0),
                StrokePoint(x: 50, y: 80, pressure: 0.9, altitude: 1.1, azimuth: 0.5, timeOffset: 0.05),
            ],
            penStyle: .brush,
            startedAt: Date(timeIntervalSinceReferenceDate: 750_000_000.25)
        )
        let stroke2 = Stroke(
            tool: .highlighter, color: .highlighterYellow, width: 18,
            points: [StrokePoint(x: 100, y: 200), StrokePoint(x: 300, y: 200)],
            penStyle: .ball,
            startedAt: nil
        )
        let text = TextElement(
            frame: CGRect(x: 40, y: 50, width: 220, height: 90),
            text: "Hello rich text\nLine 2",
            fontSize: 18, color: .black, fillColor: ColorRGBA(r: 250, g: 231, b: 120),
            runs: [
                TextRun(start: 0, length: 5, bold: true, italic: true, underline: true, font: "Helvetica Neue", fontSize: 20, color: .inkRed, highlight: .highlighterYellow, align: .center),
                TextRun(start: 6, length: 4, strikethrough: true, align: .right),
            ]
        )
        let image = ImageElement(frame: CGRect(x: 300, y: 400, width: 150, height: 120), assetID: "deadbeef1234")
        let removedStroke = Stroke(tool: .pencil, color: .black, width: 2, points: [StrokePoint(x: 1, y: 2)])

        var content = PageContent(pageID: pageID, elements: [.stroke(stroke1), .stroke(stroke2), .text(text), .image(image)])
        let stamp = Stamp(millis: 1_700_000_000_000, counter: 3, replica: 42)
        var remMeta = ElementMeta(z: OrderKey("a2"), stamp: stamp, chunk: "chunk000002")
        remMeta.removed = true
        content.sync = PageSyncMeta(
            meta: [
                stroke1.id: ElementMeta(z: OrderKey("a0"), stamp: stamp, chunk: "chunk000001"),
                stroke2.id: ElementMeta(z: OrderKey("a1"), stamp: stamp, chunk: "chunk000001"),
                removedStroke.id: remMeta,
            ],
            removed: [.stroke(removedStroke)]
        )

        let encoded = PageCodec.encode(content)
        #expect(PageCodec.isBinary(encoded))
        let decoded = try PageCodec.decode(encoded, pageID: pageID)
        #expect(decoded == content)

        // Legacy JSON still decodes transparently through PageCodec.
        let jsonData = try JSONEncoder().encode(content)
        #expect(!PageCodec.isBinary(jsonData))
        let fromJSON = try PageCodec.decode(jsonData, pageID: pageID)
        #expect(fromJSON == content)

        // Truncated binary throws corruptPage.
        let truncated = encoded.prefix(encoded.count / 2)
        #expect(throws: StorageError.corruptPage(pageID)) {
            _ = try PageCodec.decode(Data(truncated), pageID: pageID)
        }
    }

    @Test func undoFastEncodingMatchesJSONEncoderByteForByte() async throws {
        let store = try freshStore()
        let (doc, p0) = try store.newNotebook()
        await doc.loadUndo()
        let s1 = Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 10, y: 10), StrokePoint(x: 40, y: 50)])
        try doc.apply(.add([.stroke(s1)]), to: p0)
        try doc.setPaper(PaperStyle(pattern: .grid), for: p0)
        try doc.setBookmark("Chapter 1", forPage: p0)
        try doc.save()
        _ = try doc.undo()
        doc.checkpoint()   // or the save only appends what changed
        try doc.save()

        #expect(try Data(contentsOf: UndoFile.url(doc.packageURL)) == sortedJSON(doc.undoFile()))
    }

    @Test func libraryStoreCachedProjectionsAndContentVersion() throws {
        let store = try freshStore(), root = store.rootURL
        let f1 = try store.createFolder(name: "Math")
        let f2 = try store.createFolder(name: "Sub", parent: f1.id)
        let t1 = try store.createTag(name: "Exam")

        let v0 = store.contentVersion
        let nb1 = try store.createNotebook(title: "Calc", coverColor: .inkBlue, folderID: f1.id)
        let nb2 = try store.createNotebook(title: "Top", coverColor: .black)
        try store.setTags(nb1.id, [t1.id])
        #expect(store.contentVersion > v0)

        #expect(store.summary(nb1.id)?.id == nb1.id)
        #expect(store.summary(nb2.id)?.id == nb2.id)
        #expect(store.notebookCount(inFolder: f1.id) == 1)
        #expect(store.notebookCount(inFolder: nil) == 1)
        #expect(store.notebookCount(withTag: t1.id) == 1)
        #expect(store.folder(for: f2.id)?.parentID == f1.id)
        #expect(store.childFolders(of: f1.id).map(\.id) == [f2.id])

        // Opening a notebook updates lastOpenedAt without bumping contentVersion (prevents search re-index storm).
        let vBeforeOpen = store.contentVersion
        let doc = try store.openNotebook(nb1.id, touch: true)
        #expect(doc.notebook.lastOpenedAt != nil)
        #expect(store.contentVersion == vBeforeOpen)

        // A reload uses the index.
        let reloaded = try freshStore(root)
        #expect(reloaded.lastLoadUsedIndex)
        #expect(reloaded.notebooks.count == 2)
        #expect(reloaded.notebookCount(inFolder: f1.id) == 1)
        #expect(reloaded.notebookCount(withTag: t1.id) == 1)
    }

    @Test func documentPerPageRevisionDirtyRectAndThumbnailRead() async throws {
        let store = try freshStore()
        let (doc, p0) = try store.newNotebook("Pages")
        let p1 = try doc.addPage().id
        try doc.save()

        let r0Before = doc.pageRevision(for: p0)
        let r1Before = doc.pageRevision(for: p1)
        let s = Stroke(tool: .pen, color: .black, width: 4, points: [StrokePoint(x: 50, y: 60), StrokePoint(x: 120, y: 90)])
        try doc.apply(.add([.stroke(s)]), to: p0)
        let r0After = doc.pageRevision(for: p0)
        #expect(r0After == r0Before + 1)
        #expect(doc.pageRevision(for: p1) == r1Before)
        let hint = try #require(doc.lastDirtyRect(for: p0))
        #expect(hint.revision == r0After)
        #expect(hint.rect.contains(s.bounds))

        // Thumbnail loader must not pollute document cache for an uncached page.
        try doc.save()
        doc.trimCache(keeping: [])
        #expect(doc.cachedContent(p0) == nil)
        let thumbContent = try await doc.loadContentForThumbnail(for: p0)
        #expect(thumbContent.elements.count == 1)
        #expect(doc.cachedContent(p0) == nil)
    }

    @Test func incrementalPageDeltaRoundTripCompactionAndStaleRejection() throws {
        let store = try freshStore(), root = store.rootURL
        let (doc, pageID) = try store.newNotebook("Delta")

        // Seed 150 strokes so the page crosses the >= 128 threshold for incremental deltas.
        try doc.apply(.add((0..<150).map { inkStroke(Float($0 * 3)) }), to: pageID)
        try doc.save()

        let baseFile = Layout.pageFile(doc.packageURL, pageID)
        let deltaFile = PageCodec.deltaURL(for: baseFile)
        #expect(FileManager.default.fileExists(atPath: baseFile.path))
        #expect(!FileManager.default.fileExists(atPath: deltaFile.path))

        // Append 3 individual strokes, saving after each -> should write `.delta` without rewriting base.
        let appended = (0..<3).map { inkStroke(500 + Float($0 * 15), color: .inkRed) }
        for s in appended {
            try doc.apply(.add([s]), to: pageID)
            try doc.save()
        }
        #expect(FileManager.default.fileExists(atPath: deltaFile.path))

        // Fresh read from disk must merge base + delta transparently.
        let loaded = try NotebookDocument.readContent(at: baseFile, pageID: pageID)
        #expect(loaded.elements.count == 153)
        #expect(loaded.elements.suffix(3) == appended)
        for e in appended {
            #expect(loaded.sync?.meta[e.id] != nil)
        }

        // Synchronous `content(for:)` after `trimCache` AND `duplicateNotebook` must also see `.delta` strokes!
        doc.trimCache(keeping: [])
        let syncReloaded = try doc.content(for: pageID)
        #expect(syncReloaded.elements.count == 153)
        #expect(syncReloaded.elements.suffix(3) == appended)
        let dupSummary = try store.duplicateNotebook(doc.notebook.id)
        let dupDoc = try store.openNotebook(dupSummary.id)
        let dupContent = try dupDoc.content(for: dupDoc.notebook.pages[0].id)
        #expect(dupContent.elements.count == 153)

        // SearchIndexer stamp must change when `.delta` updates.
        let indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
        let stampBefore = indexer.stamp(page: doc.notebook.pages[0], file: baseFile)
        try doc.apply(.add([inkStroke(50)]), to: pageID)
        try doc.save()
        let stampAfter = indexer.stamp(page: doc.notebook.pages[0], file: baseFile)
        #expect(stampBefore != stampAfter)

        // Non-append edit (remove) must compact into base file and remove `.delta`.
        try doc.apply(.remove([appended[0].id]), to: pageID)
        try doc.save()
        #expect(!FileManager.default.fileExists(atPath: deltaFile.path))
        let afterCompact = try NotebookDocument.readContent(at: baseFile, pageID: pageID)
        #expect(afterCompact.elements.count == 153)
        #expect(!afterCompact.elements.contains { $0.id == appended[0].id })
    }

    /// Every field, with the empty and the full form of each optional and list.
    @Test func indexKeepsEverySummaryAsItWas() throws {
        let root = testTempURL("PerfIndex")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: "index.bin")
        var full = Notebook(
            title: "Quote \"Hello\" \\ Slash \n Newline \t Tab 日本語",
            defaultPaper: PaperStyle(pattern: .cornell, spacing: 28, lineColor: .ruleBlue, backgroundColor: .white),
            coverColor: .inkRed
        )
        full.folderIDs = [UUID(), UUID()]
        full.tagIDs = [UUID()]
        full.isFavorite = true
        full.lastOpenedAt = Date(timeIntervalSinceReferenceDate: 700_000_000.125)
        full.deletedAt = .now
        var page = PageInfo(pdfBacking: PDFPageRef(assetID: "abc", pageIndex: 1))
        page.tagIDs = [UUID(), UUID()]
        page.links = [PageLink(rect: CGRect(x: 1, y: 2, width: 3, height: 4), target: LinkTarget(notebookID: UUID())),
                      PageLink(rect: .zero, target: LinkTarget(notebookID: UUID(), pageID: UUID(), rect: CGRect(x: 5, y: 6, width: 7, height: 8)))]
        full.insertPage(PageInfo())
        full.insertPage(page)
        var summary = NotebookSummary(full)
        summary.trashedPageTagIDs = [UUID()]
        let papers = PaperStyle.Pattern.allCases.map { NotebookSummary(Notebook(title: "", defaultPaper: PaperStyle(pattern: $0))) }
        let index = LibraryIndex(notebooks: [summary] + papers, unreadable: [UUID()])
        try IndexWriter().write(index, to: url, generation: 1)

        let read = LibraryIndex.read(url)
        #expect(read.index?.notebooks == index.notebooks && read.index?.unreadable == index.unreadable)
        #expect(read.opened == [full.id: full.lastOpenedAt!])
    }

    /// Cut off anywhere, or with a huge count: no index, no crash and no huge allocation.
    @Test func aDamagedIndexIsRejected() throws {
        let root = testTempURL("PerfCrafted")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: "index.bin")
        var notebook = Notebook(title: "")
        notebook.lastOpenedAt = .now
        let good = LibraryIndex(notebooks: [NotebookSummary(notebook)], unreadable: []).encoded()
        try good.write(to: url)
        #expect(LibraryIndex.read(url).index != nil)

        for n in 0..<good.count {
            try good.prefix(n).write(to: url)
            #expect(LibraryIndex.read(url).index == nil)
        }
        // Counts: dates, notebooks, then the folders after the notebook's id, title and colour.
        let dates = 5, notebooks = dates + 4 + 24, folders = notebooks + 4 + 16 + 4 + 4
        for at in [dates, notebooks, folders] {
            var crafted = good
            crafted.replaceSubrange(at..<at + 4, with: [0xFF, 0xFF, 0xFF, 0xFF])
            try crafted.write(to: url)
            let read = LibraryIndex.read(url)
            #expect(read.index == nil)
            #expect(read.opened.isEmpty == (at == dates), "the dates are read even if the rest is damaged")
        }
    }

    /// A small file that claims a huge list is refused at the count (`badValue`), before memory is reserved for it, and
    /// not only when the data runs out (`truncated`).
    @Test(arguments: 0..<3) func craftedDeltaCountIsRefusedBeforeReserving(list: Int) throws {
        let sig = PageCodec.StatSig(size: 1, mtimeSec: 2, mtimeNsec: 3)
        let empty = PageCodec.encodeDelta(baseStat: sig, elements: [], meta: [:])
        #expect(empty.count == 41)   // header (29), then the counts of elements, chunks and meta
        var content = PageContent(pageID: UUID())
        try PageCodec.applyDelta(empty, expectedBaseStat: sig, to: &content)

        var crafted = empty + Data(count: 64)
        crafted.replaceSubrange((29 + list * 4)..<(33 + list * 4), with: withUnsafeBytes(of: UInt32(1_000_000).littleEndian) { Data($0) })
        do {
            try PageCodec.applyDelta(crafted, expectedBaseStat: sig, to: &content)
            Issue.record("a list of 1,000,000 in \(crafted.count) bytes was accepted")
        } catch BinaryError.badValue {}
        #expect(content.elements.isEmpty)
    }
}
