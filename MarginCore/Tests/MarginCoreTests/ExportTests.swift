import CoreGraphics
import CoreText
import Foundation
import Synchronization
import Testing
@testable import MarginCore

// Milestone M8 open data: export bundle, flattened PDF, import (ADR-011, docs/format.md).

// MARK: Fixtures

/// The committed golden bundle; also the worked example in docs/format.md.
/// Regenerate after a deliberate format change: MARGIN_REGENERATE_FIXTURES=1 swift test --filter golden
private let fixtureURL = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "Fixtures/Sample.marginexport", directoryHint: .isDirectory)

/// A valid 1×1 PNG.
private let pngBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

private func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }
private let goldenDate = Date(timeIntervalSinceReferenceDate: 815_000_000.25)
private let goldenPoints = [
    StrokePoint(x: 72, y: 72, pressure: 0.25, altitude: 1.2, azimuth: 0.5, timeOffset: 0),
    StrokePoint(x: 80.5, y: 75.25, pressure: 0.5, altitude: 1.2, azimuth: 0.5, timeOffset: 0.008),
    StrokePoint(x: 96.125, y: 74, pressure: 0.75, altitude: 1.1, azimuth: 0.6, timeOffset: 0.016),
]

/// A small notebook with fixed ids and dates: two pages, every element kind, tags, a folder, a link and a PDF page
/// whose file isn't on disk (so the manifest lists it as not included).
private func goldenSource(in dir: URL) throws -> ExportSource {
    let nb = uuid(1), p1 = uuid(11), p2 = uuid(12)
    let package = dir.appending(path: "\(nb.uuidString).margin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: Layout.pagesDir(package), withIntermediateDirectories: true)
    let png = try Layout.storeAsset(pngBytes, kind: .image, in: package)
    var n = Notebook(id: nb, title: "Sample", defaultPageSize: .a4, defaultPaper: .lined, coverColor: .inkBlue, createdAt: goldenDate)
    n.tagIDs = [uuid(101)]
    n.folderIDs = [uuid(201)]
    n.insertPage(PageInfo(id: p1, size: .a4, paper: .lined, createdAt: goldenDate, tagIDs: [uuid(102)],
                          links: [PageLink(id: uuid(301), rect: CGRect(x: 400, y: 700, width: 120, height: 30),
                                           target: LinkTarget(notebookID: nb, pageID: p2))]))
    n.insertPage(PageInfo(id: p2, size: .letter, pdfBacking: PDFPageRef(assetID: String(repeating: "ab", count: 32), pageIndex: 0),
                          createdAt: goldenDate))
    n.modifiedAt = goldenDate
    let content = PageContent(pageID: p1, elements: [
        .stroke(Stroke(id: uuid(21), tool: .pen, color: .black, width: 2, points: goldenPoints, penStyle: .fountain)),
        .stroke(Stroke(id: uuid(22), tool: .highlighter, color: .highlighterYellow, width: 12,
                       points: [StrokePoint(x: 70, y: 120), StrokePoint(x: 200, y: 121)])),
        .text(TextElement(id: uuid(23), frame: CGRect(x: 72, y: 160, width: 240, height: 40), text: "Hello, Margin", fontSize: 17, color: .inkRed)),
        .image(ImageElement(id: uuid(24), frame: CGRect(x: 72, y: 220, width: 100, height: 100), assetID: png.id)),
    ])
    try Layout.write(content, to: Layout.pageFile(package, p1))
    return ExportSource(notebook: n, packageURL: package, tagNames: [uuid(101): "School", uuid(102): "Exam"],
                        folderNames: [uuid(201): "Term 1"], notebookTitles: [nb: "Sample"])
}

private func emptyFolder() throws -> URL {
    let url = testTempURL("MarginExportTests")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func names(in folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }

/// A copy of the committed bundle that a test may damage.
private func fixtureCopy() throws -> URL {
    let bundle = try emptyFolder().appending(path: "copy.marginexport")
    try FileManager.default.copyItem(at: fixtureURL, to: bundle)
    return bundle
}

/// Replaces `old`, which must be there, in a text file.
private func rewrite(_ url: URL, _ old: String, _ new: String) throws {
    let text = try String(contentsOf: url, encoding: .utf8)
    try #require(text.contains(old))
    try text.replacingOccurrences(of: old, with: new).write(to: url, atomically: true, encoding: .utf8)
}

/// Collects what a progress or damage callback reports, from any thread.
private final class Reports: Sendable {
    private let log = Mutex<[Int]>([])
    func add(_ n: Int) { log.withLock { $0.append(n) } }
    /// What was reported since the last call.
    func take() -> [Int] {
        log.withLock { log in
            defer { log = [] }
            return log
        }
    }
}

private func json(_ url: URL) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)) }

private func files(in dir: URL) -> [String] {
    (FileManager.default.enumerator(atPath: dir.path)?.allObjects as? [String] ?? []).sorted()
}

// MARK: Golden file

@Test func goldenBundleMatchesTheCommittedFixture() async throws {
    let dir = try emptyFolder()
    let source = try goldenSource(in: dir)
    let out = try await NotebookExporter.exportBundle(source, into: dir, appVersion: "Margin 1.0 (1)", exportedAt: goldenDate)
    #expect(out.lastPathComponent == "Sample.marginexport")
    if ProcessInfo.processInfo.environment["MARGIN_REGENERATE_FIXTURES"] == "1" {
        try? FileManager.default.removeItem(at: fixtureURL)
        try FileManager.default.createDirectory(at: fixtureURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: out, to: fixtureURL)
    }
    #expect(files(in: out) == files(in: fixtureURL))
    for path in ["manifest.json", "pages/1.json", "pages/2.json"] {
        #expect(try json(out.appending(path: path)) == json(fixtureURL.appending(path: path)), "\(path)")
    }
    // Deterministic: the same notebook exports to the same bytes.
    let again = try await NotebookExporter.exportBundle(source, into: dir, appVersion: "Margin 1.0 (1)", exportedAt: goldenDate)
    #expect(again.lastPathComponent == "Sample 2.marginexport")
    for path in ["manifest.json", "pages/1.json"] {
        #expect(try Data(contentsOf: out.appending(path: path)) == Data(contentsOf: again.appending(path: path)))
    }
}

/// What a third-party script would do with only docs/format.md: plain JSON, numbers as doubles, no Margin types.
@Test func fixtureReadsWithPlainJSONAndTheSpec() throws {
    let manifest = try readJSON(fixtureURL.appending(path: "manifest.json"))
    #expect(manifest["format"] as? String == "margin-export")
    #expect(manifest["formatVersion"] as? Int == 2)
    #expect(manifest["pageCount"] as? Int == 2)
    let page = try readJSON(fixtureURL.appending(path: "pages/1.json"))
    let elements = try #require(page["elements"] as? [[String: Any]])
    #expect(elements.map { $0["type"] as? String } == ["stroke", "stroke", "text", "image"])
    let pen = elements[0]
    #expect(pen["tool"] as? String == "pen" && pen["color"] as? String == "#000000FF" && pen["width"] as? Double == 2)
    // Points: [x, y, pressure, altitude, azimuth, t]; parsed as doubles, then narrowed to float32 = the exact samples.
    let pts = try #require(pen["points"] as? [[Double]]).map { $0.map(Float.init) }
    #expect(pts == goldenPoints.map { [$0.x, $0.y, $0.pressure, $0.altitude, $0.azimuth, $0.timeOffset] })
    let image = elements[3]
    let asset = try #require(image["asset"] as? String)
    #expect(FileManager.default.fileExists(atPath: fixtureURL.appending(path: "assets/\(asset)").path))
}

@Test @MainActor func theCommittedFixtureImports() async throws {
    let store = try freshStore()
    let summary = try await store.importBundle(at: fixtureURL).notebook
    #expect(summary.title == "Sample" && summary.pageCount == 2 && summary.id != uuid(1))
    #expect(Set(store.tags.map(\.name)) == ["School", "Exam"])
    let doc = try store.openNotebook(summary.id)
    let (p1, p2) = (doc.notebook.pages[0], doc.notebook.pages[1])
    #expect(p1.id != uuid(11) && p1.paper == .lined)
    #expect(p2.pdfBacking == nil && p2.size == .letter)   // the PDF wasn't exported: the page keeps its size
    #expect(p1.links.count == 1 && p1.links[0].target == LinkTarget(notebookID: summary.id, pageID: p2.id))
    let elements = try doc.content(for: p1.id).elements
    #expect(elements.count == 4)
    guard case .stroke(let s) = elements[0], case .image(let img) = elements[3] else { Issue.record("kinds"); return }
    #expect(s.points == goldenPoints && s.id != uuid(21))
    #expect(try Data(contentsOf: doc.assetURL(img.assetID)) == pngBytes)
}

// MARK: Round trip

/// `e` without what an import may change: ids, and the payload of a NaN (JSON keeps "NaN" only).
private func content(_ e: CanvasElement) -> [String] {
    switch e {
    case .stroke(let s):
        let numbers = [s.width] + s.points.flatMap { [$0.x, $0.y, $0.pressure, $0.altitude, $0.azimuth, $0.timeOffset] }
        return ["\(s.tool) \(s.penStyle) \(s.color)"] + numbers.map { $0.isNaN ? "NaN" : String($0.bitPattern) }
    case .text(let t): return ["\(t.frame) \(t.text) \(t.fontSize) \(t.color)"]
    case .image(let i): return ["\(i.frame) \(i.assetID)"]
    }
}

@Test @MainActor func exportThenImportKeepsEveryStrokeExactly() async throws {
    let store = try freshStore(), root = store.rootURL
    let physics = try store.createTag(name: "Physics")
    let pdf = makePDF([Spec(media: CGRect(x: 0, y: 0, width: 612, height: 792)), Spec(media: CGRect(x: 0, y: 0, width: 300, height: 500))])
    let summary = try store.importPDF(data: pdf, title: "Round: trip/1")
    try store.setTags(summary.id, [physics.id])
    let doc = try store.openNotebook(summary.id)
    let blank = try doc.addPage()
    try doc.setPaper(PaperStyle(pattern: .grid, spacing: 18.5, lineColor: .inkGray, backgroundColor: ColorRGBA(r: 250, g: 248, b: 240)), for: blank.id)
    let png = try doc.addAsset(pngBytes, kind: .image)

    var rng = SplitMix64(seed: 11)
    func f(_ r: ClosedRange<Float>) -> Float { Float.random(in: r, using: &rng) }
    var strokes: [CanvasElement] = []
    for tool in [InkTool.pen, .pencil, .highlighter] {
        for style in PenStyle.allCases {
            let pts = (0..<40).map { _ in StrokePoint(x: f(0...600), y: f(0...790), pressure: f(0...1), altitude: f(0...1.6),
                                                      azimuth: f(-3.2...3.2), timeOffset: f(0...5)) }
            strokes.append(.stroke(Stroke(tool: tool, color: ColorRGBA(r: .random(in: 0...255, using: &rng), g: 7, b: 200, a: 180),
                                          width: f(0.5...30), points: pts, penStyle: style)))
        }
    }
    strokes.append(.stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: .nan, y: 1), StrokePoint(x: -0.0, y: .infinity)])))
    let pages = doc.notebook.pages
    try doc.apply(.add(strokes), to: pages[0].id)
    try doc.apply(.add([.text(TextElement(frame: CGRect(x: 10.25, y: 20, width: 200, height: 50), text: "Ünïcode ✓\nline 2", fontSize: 21.5)),
                        .image(ImageElement(frame: CGRect(x: 30, y: 40, width: 50, height: 60), assetID: png.id)),
                        inkStroke(5, points: 7, color: .inkGreen)]), to: blank.id)
    try doc.setTags([physics.id], forPage: blank.id)
    try doc.setBookmark("Ch 1", forPage: pages[0].id)
    try doc.setBookmark("", forPage: blank.id)
    try doc.setPaper(PaperStyle(pattern: .cornell), for: pages[1].id)
    try doc.setLinks([PageLink(rect: CGRect(x: 1, y: 2, width: 3, height: 4), target: LinkTarget(notebookID: summary.id, pageID: blank.id)),
                      PageLink(rect: CGRect(x: 5, y: 6, width: 7, height: 8), target: LinkTarget(notebookID: uuid(9), pageID: uuid(10)))],
                     forPage: pages[1].id)
    // Unsaved edits: exportSource saves them first.
    #expect(doc.hasUnsavedChanges)
    let source = try store.exportSource(summary.id)
    #expect(!doc.hasUnsavedChanges)
    let bundle = try await NotebookExporter.exportBundle(source, into: root)
    #expect(bundle.lastPathComponent == "Round- trip-1.marginexport")

    let pendingBefore = store.sync.pending
    let imported = try await store.importBundle(at: bundle).notebook
    #expect(imported.id != summary.id && imported.title == "Round: trip/1" && imported.tagIDs == [physics.id])
    #expect(store.tags.count == 1)   // matched by name, not duplicated

    // Read back from disk through a fresh store.
    let store2 = try freshStore(root)
    let original = try store2.openNotebook(summary.id), copy = try store2.openNotebook(imported.id)
    #expect(copy.notebook.pages.count == original.notebook.pages.count)
    for (a, b) in zip(original.notebook.pages, copy.notebook.pages) {
        #expect(a.id != b.id)
        #expect(a.size == b.size && a.paper == b.paper && a.tagIDs == b.tagIDs && a.bookmark == b.bookmark)
        #expect(a.pdfBacking == b.pdfBacking)   // same bytes, same sha256
        let ea = try original.content(for: a.id).elements, eb = try copy.content(for: b.id).elements
        #expect(ea.map(content) == eb.map(content))
        #expect(zip(ea, eb).allSatisfy { $0.id != $1.id })
    }
    #expect(copy.notebook.bookmarkedPages.map(\.bookmark) == original.notebook.bookmarkedPages.map(\.bookmark) && copy.notebook.bookmarkedPages.count == 2)
    #expect(copy.notebook.bookmarkedPages.allSatisfy { (copy.notebook.sync?.pages[$0.id]?.bookmarkS ?? .zero) != .zero })   // stamped, so it syncs
    let links = copy.notebook.pages[1].links
    #expect(links.count == 2)
    #expect(links.contains { $0.target == LinkTarget(notebookID: imported.id, pageID: copy.notebook.pages[2].id) })
    #expect(links.contains { $0.target == LinkTarget(notebookID: uuid(9), pageID: uuid(10)) })
    #expect(try Data(contentsOf: copy.assetURL(png.id)) == pngBytes)
    try checkInvariants(copy, "imported")

    // Everything is pending for sync: notebook, every page, its ink and both assets.
    let added = store.sync.pending.subtracting(pendingBefore)
    #expect(added.contains(.notebook(imported.id)))
    for p in copy.notebook.pages { #expect(added.contains(.page(imported.id, p.id))) }
    #expect(added.contains(.asset(imported.id, sha: png.id)))
    #expect(added.contains(.asset(imported.id, sha: pages[0].pdfBacking!.assetID)))
    let inked = Set(added.compactMap { $0.zone == RecordKey.zone(imported.id) ? $0.chunkParts?.page : nil })
    #expect(inked == [copy.notebook.pages[0].id, copy.notebook.pages[2].id])
}

@Test @MainActor func importRefusesNewerAndUnsafeBundles() async throws {
    let store = try freshStore(), root = store.rootURL
    let newerBundle = try fixtureCopy()
    // One past what this build reads, whatever that is.
    let newer: Int = ExportFormat.formatVersion + 1
    try rewrite(newerBundle.appending(path: "manifest.json"), "\"formatVersion\" : \(ExportFormat.formatVersion)", "\"formatVersion\" : \(newer)")
    await #expect(throws: ExportError.unsupportedFormatVersion(found: newer, supported: ExportFormat.formatVersion)) {
        try await store.importBundle(at: newerBundle)
    }

    // An image pointing outside the bundle is refused, and nothing is left behind.
    let bundle = try fixtureCopy(), pageURL = bundle.appending(path: "pages/1.json")
    let page = try String(contentsOf: pageURL, encoding: .utf8)
    let asset = try #require(page.range(of: "\"asset\":\"").map { String(page[$0.upperBound...].prefix(64)) })
    try rewrite(pageURL, asset, "../../../../etc/passwd")
    await #expect(throws: ExportError.self) { try await store.importBundle(at: bundle) }
    #expect(store.notebooks.isEmpty && store.tags.isEmpty)
    #expect(try names(in: root.appending(path: "Notebooks")).isEmpty)
}

/// THE-87: a bundle that lists no pages used to become a notebook the editor can't show. It gets one blank page in the
/// notebook's own size and paper instead of being refused, so a restored backup keeps its flashcards.
@Test @MainActor func importOfABundleWithoutPagesAddsABlankPage() async throws {
    let root = try emptyFolder()
    let store = try freshStore(root.appending(path: "library"))
    let original = try store.createNotebook(title: "Empty", paper: .lined, pageSize: .letter, coverColor: .black)
    let source = CardSource(pageID: try #require(original.firstPageID), rect: CGRect(x: 1, y: 2, width: 3, height: 4))
    try store.addCards([Card(front: "ATP", back: "Energy", source: source, createdAt: goldenDate)], to: original.id)
    let bundle = try await NotebookExporter.exportBundle(try store.exportSource(original.id), into: root)
    try rewrite(bundle.appending(path: "manifest.json"), "\"pageCount\" : 1", "\"pageCount\" : 0")
    try FileManager.default.removeItem(at: bundle.appending(path: "pages"))

    let result = try await store.importBundle(at: bundle)
    #expect(result.notebook.pageCount == 1 && result.unreadablePages.isEmpty)

    // Read back from disk through a fresh store.
    let again = try freshStore(store.rootURL)
    let doc = try again.openNotebook(result.notebook.id)
    #expect(doc.notebook.title == "Empty" && doc.notebook.pages.count == 1)
    let page = try #require(doc.notebook.pages.first)
    #expect(page.size == .letter && page.paper == .lined && page.pdfBacking == nil)
    #expect(try doc.content(for: page.id).elements.isEmpty)
    #expect(again.sync.pending.contains(.page(result.notebook.id, page.id)), "the added page syncs like any other")
    let cards = try again.cards(in: result.notebook.id)
    #expect(cards.map(\.card.front) == ["ATP"])
    #expect(cards.first?.card.source == nil, "the card's page isn't in the bundle; the blank page isn't it")
    // It can be written on.
    try doc.apply(.add([inkStroke()]), to: page.id)
    try doc.save()
}

@Test @MainActor func importRefusesAbsurdPageSizes() async throws {
    let store = try freshStore(), bundle = try fixtureCopy()
    try rewrite(bundle.appending(path: "pages/1.json"), "\"size\":{\"height\":841.89,\"width\":595.28}",
                "\"size\":{\"height\":1e300,\"width\":1e300}")
    await #expect(throws: ExportError.self) { try await store.importBundle(at: bundle) }
    #expect(store.notebooks.isEmpty)
}

/// A 1e300 pt page once made a dotted/lined paper pattern allocate 34 GB. Sizes here stay small enough that a
/// regression fails the count check instead of exhausting memory.
@Test func paperPatternIsBoundedOnHugePages() {
    func count(_ pattern: PaperStyle.Pattern, spacing: Double, side: Double) -> Int {
        var n = 0
        let size = CGSize(width: side, height: side)
        PageRenderer.patternPath(PaperStyle(pattern: pattern, spacing: spacing), pageSize: size, rect: CGRect(origin: .zero, size: size))
            .applyWithBlock { if $0.pointee.type == .moveToPoint { n += 1 } }
        return n
    }
    #expect(count(.lined, spacing: 2, side: 10_000_000) <= 10_000)
    #expect(count(.grid, spacing: 2, side: 10_000_000) <= 20_000)
    // About 600 x 600 dots is over the cap, so nothing is drawn (about 90 MB if the cap regresses, not gigabytes).
    #expect(count(.dotted, spacing: 1000, side: 600_000) == 0)
}

/// `pageIndex + 1` used to overflow (and crash) for Int.max from a damaged file or bundle.
@Test func pdfPageLookupIsSafeForAnyIndex() throws {
    let doc = try #require(CGPDFDocument(CGDataProvider(data: blankPDF() as CFData)!))
    #expect(doc.page(index: 0) != nil)
    for bad in [-1, 1, Int.max, Int.min] { #expect(doc.page(index: bad) == nil) }
}

@Test @MainActor func importRefusesLinksOutOfTheBundle() async throws {
    let store = try freshStore(), root = store.rootURL
    let secret = root.appending(path: "secret.txt")
    try Data("not yours".utf8).write(to: secret)
    for victim in ["assets/6b7fa434f92a8b80aab02d9bf1a12e49ffcae424e4013a1c4f68b67e3d2bbcd0", "pages/2.json"] {
        let bundle = try fixtureCopy()
        try FileManager.default.removeItem(at: bundle.appending(path: victim))
        try FileManager.default.createSymbolicLink(at: bundle.appending(path: victim), withDestinationURL: secret)
        await #expect(throws: ExportError.self, "\(victim)") { try await store.importBundle(at: bundle) }
    }
    #expect(store.notebooks.isEmpty && store.tags.isEmpty)
    #expect(try names(in: root.appending(path: "Notebooks")).isEmpty)
}

@Test @MainActor func aCancelledExportKeepsTheOldFileAndACompleteOneReplacesIt() async throws {
    let store = try freshStore(), root = store.rootURL
    let summary = try store.importPDF(data: textPDF(pages: 5), title: "Five")
    let source = try store.exportSource(summary.id)
    let out = root.appending(path: "Five.pdf")
    try Data("old".utf8).write(to: out)
    let result = await Task.detached {
        try await NotebookExporter.exportPDF(source, to: out) { done, _ in if done == 2 { withUnsafeCurrentTask { $0?.cancel() } } }
    }.result
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(try Data(contentsOf: out) == Data("old".utf8))
    try await NotebookExporter.exportPDF(source, to: out)
    #expect(CGPDFDocument(out as CFURL)?.numberOfPages == 5)
    #expect(try names(in: root).filter { $0.hasSuffix(".tmp") }.isEmpty)   // root also holds the library's .sync
}

// MARK: PDF

/// Raw operand bytes of every Tj and TJ string on a page, following form XObjects (`Do`). CoreText draws glyph ids,
/// so the bytes are compared, not decoded.
private final class TextScan {
    var shown: [Data] = []
    let table: OpaquePointer

    init() {
        table = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(table, "Tj") { s, info in
            var str: CGPDFStringRef?
            if CGPDFScannerPopString(s, &str), let str { TextScan.of(info).add(str) }
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { s, info in
            var arr: CGPDFArrayRef?
            guard CGPDFScannerPopArray(s, &arr), let arr else { return }
            for i in 0..<CGPDFArrayGetCount(arr) {
                var str: CGPDFStringRef?
                if CGPDFArrayGetString(arr, i, &str), let str { TextScan.of(info).add(str) }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { s, info in
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(s, &name), let name else { return }
            let cs = CGPDFScannerGetContentStream(s)
            var stream: CGPDFStreamRef?
            guard let obj = CGPDFContentStreamGetResource(cs, "XObject", name), CGPDFObjectGetValue(obj, .stream, &stream),
                  let stream, let dict = CGPDFStreamGetDictionary(stream) else { return }
            var sub: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &sub), let sub, String(cString: sub) == "Form" else { return }
            var res: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dict, "Resources", &res), let res else { return }
            let child = CGPDFContentStreamCreateWithStream(stream, res, cs)
            TextScan.of(info).scan(child)
            CGPDFContentStreamRelease(child)
        }
    }

    deinit { CGPDFOperatorTableRelease(table) }

    static func of(_ info: UnsafeMutableRawPointer?) -> TextScan { Unmanaged<TextScan>.fromOpaque(info!).takeUnretainedValue() }

    func add(_ s: CGPDFStringRef) {
        if let p = CGPDFStringGetBytePtr(s) { shown.append(Data(bytes: p, count: CGPDFStringGetLength(s))) }
    }

    func scan(_ cs: CGPDFContentStreamRef) {
        let scanner = CGPDFScannerCreate(cs, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
    }

    static func strings(_ page: CGPDFPage) -> [Data] {
        let scan = TextScan(), cs = CGPDFContentStreamCreateWithPage(page)
        scan.scan(cs)
        CGPDFContentStreamRelease(cs)
        return scan.shown
    }
}

/// A PDF page with a few lines of real text.
private func textPDF(pages: Int, size: CGSize = CGSize(width: 612, height: 792)) -> Data {
    makePDF(Array(repeating: Spec(media: CGRect(origin: .zero, size: size)), count: pages)) { ctx, i in
        for l in 0..<3 {
            ctx.textPosition = CGPoint(x: 40, y: size.height - 60 - CGFloat(l) * 18)
            CTLineDraw(textLine("Page \(i + 1) line \(l + 1) of the original", size: 12), ctx)
        }
    }
}

/// Is the pixel at page point (x, y) (top-left origin) dark, in a 1 px-per-point render of the page?
private func isDark(_ page: CGPDFPage, _ x: Int, _ y: Int) throws -> Bool {
    let img = try PDFPageRenderer.render(page, rect: CGRect(origin: .zero, size: PDFSupport.displaySize(page)), scale: 1)
    return isDarkPixel(img, x, y)
}

@Test @MainActor func pdfExportKeepsPagesSizesOriginalTextAndOrientation() async throws {
    let store = try freshStore(), root = store.rootURL
    let source = textPDF(pages: 2, size: CGSize(width: 500, height: 300))
    let summary = try store.importPDF(data: source, title: "PDF")
    let doc = try store.openNotebook(summary.id)
    let blank = try doc.addPage()
    try doc.setPaper(.lined, for: blank.id)
    // A fat stroke in the top-left corner of the blank page: it must come out top-left, not bottom-left.
    try doc.apply(.add([.stroke(Stroke(tool: .pen, color: .black, width: 20, points: [StrokePoint(x: 30, y: 30), StrokePoint(x: 60, y: 30)],
                                       penStyle: .ball))]), to: blank.id)
    try doc.apply(.add([inkStroke(100)]), to: doc.notebook.pages[0].id)
    let out = root.appending(path: "out.pdf")
    let onMain = Mutex(false)
    let calls = Reports()
    try await NotebookExporter.exportPDF(try store.exportSource(summary.id), to: out) { done, total in
        if Thread.isMainThread { onMain.withLock { $0 = true } }
        calls.add(done)
        #expect(total == 3)
    }
    #expect(!onMain.withLock { $0 })
    #expect(calls.take() == [1, 2, 3])
    let pdf = try #require(CGPDFDocument(out as CFURL))
    #expect(pdf.numberOfPages == 3)
    for (i, page) in doc.notebook.pages.enumerated() {
        let box = try #require(pdf.page(at: i + 1)).getBoxRect(.mediaBox)
        #expect(abs(box.width - page.size.width) < 0.01 && abs(box.height - page.size.height) < 0.01)
    }
    // The original text survives as text (same string operands), drawn from the embedded original page.
    let sourcePage = try #require(CGPDFDocument(CGDataProvider(data: source as CFData)!)?.page(at: 1))
    let original = TextScan.strings(sourcePage)
    #expect(!original.isEmpty)
    #expect(TextScan.strings(try #require(pdf.page(at: 1))) == original)
    let flat = try #require(pdf.page(at: 3))
    #expect(try isDark(flat, 45, 30))
    #expect(try !isDark(flat, 45, Int(blank.size.height) - 30))

    // A page range.
    let part = root.appending(path: "part.pdf")
    try await NotebookExporter.exportPDF(try store.exportSource(summary.id), pages: 1..<3, to: part)
    let partDoc = try #require(CGPDFDocument(part as CFURL))
    #expect(partDoc.numberOfPages == 2)
    #expect(partDoc.page(at: 2)?.getBoxRect(.mediaBox).size == CGSize(width: blank.size.width, height: blank.size.height))
    await #expect(throws: ExportError.invalidPageRange) {
        try await NotebookExporter.exportPDF(try store.exportSource(summary.id), pages: 2..<9, to: root.appending(path: "bad.pdf"))
    }
    await #expect(throws: ExportError.invalidPageRange) {
        try await NotebookExporter.exportPDF(try store.exportSource(summary.id), pages: 1..<1, to: root.appending(path: "bad.pdf"))
    }
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "bad.pdf").path))
}

// MARK: Cancellation

@Test @MainActor func cancellingStopsEarlyAndLeavesNothingBehind() async throws {
    let store = try freshStore()
    let summary = try store.importPDF(data: textPDF(pages: 30), title: "Long")
    let source = try store.exportSource(summary.id)
    let outDir = try emptyFolder()

    for bundle in [false, true] {
        let pagesDone = Mutex(0)
        // The callback runs inside the export's task, so this cancels it right after page 3.
        let progress: @Sendable (Int, Int) -> Void = { done, _ in
            pagesDone.withLock { $0 = done }
            if done == 3 { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let task = Task.detached {
            if bundle { _ = try await NotebookExporter.exportBundle(source, into: outDir, progress: progress) }
            else { try await NotebookExporter.exportPDF(source, to: outDir.appending(path: "Long.pdf"), progress: progress) }
        }
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(pagesDone.withLock { $0 } == 3, "bundle \(bundle)")
        #expect(try names(in: outDir).isEmpty, "bundle \(bundle)")   // hidden temp files too
    }
}

// MARK: Benchmark (debug numbers; generous bounds)

@Test @MainActor func benchmarkExport500PageAnnotatedPDF() async throws {
    let store = try freshStore(), root = store.rootURL
    let summary = try store.importPDF(data: bigPDF, title: "Big")
    let doc = try store.openNotebook(summary.id)
    var rng = SplitMix64(seed: 500)
    for page in doc.notebook.pages {
        let strokes = (0..<20).map { _ -> CanvasElement in
            let x0 = Float.random(in: 40...500, using: &rng), y0 = Float.random(in: 40...700, using: &rng)
            return .stroke(Stroke(tool: .pen, color: .inkBlue, width: 2,
                                  points: (0..<30).map { StrokePoint(x: x0 + Float($0) * 3, y: y0 + sin(Float($0) / 3) * 8, pressure: 0.6) }))
        }
        try doc.apply(.add(strokes), to: page.id)
    }
    let source = try store.exportSource(summary.id)
    doc.trimCache(keeping: [])   // measure the export on its own, not the 500 cached pages

    let before = memoryMB().footprint
    let peak = Mutex(before)
    let out = root.appending(path: "big.pdf")
    let start = ContinuousClock.now
    try await NotebookExporter.exportPDF(source, to: out) { done, _ in
        if done % 25 == 0 { let m = memoryMB().footprint; peak.withLock { $0 = max($0, m) } }
    }
    let pdfTime = ContinuousClock.now - start
    let pdfMB = Double(try FileManager.default.attributesOfItem(atPath: out.path)[.size] as! Int) / 1_048_576

    let bundleStart = ContinuousClock.now
    let bundle = try await NotebookExporter.exportBundle(source, into: root)
    let bundleTime = ContinuousClock.now - bundleStart
    let growth = peak.withLock { $0 } - before
    let pagesMB = Double(try FileManager.default.contentsOfDirectory(at: bundle.appending(path: "pages"), includingPropertiesForKeys: [.fileSizeKey])
        .reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }) / 1_048_576
    print("[bench] export 500-page annotated PDF (20 strokes/page): \(pdfTime) -> \(String(format: "%.1f", pdfMB)) MB,"
          + " peak footprint +\(String(format: "%.0f", growth)) MB; open-data bundle: \(bundleTime), page JSON \(String(format: "%.1f", pagesMB)) MB")
    #expect(CGPDFDocument(out as CFURL)?.numberOfPages == 500)
    #expect(FileManager.default.fileExists(atPath: bundle.appending(path: "pages/500.json").path))
    #expect(pdfTime < .seconds(90))      // target 30 s in release on device
    #expect(bundleTime < .seconds(30))   // target 5 s
    #expect(growth < 400)                // streamed: memory must not grow with page count

    // Import (ADR-023): how long the main actor stamps pages, in one step and in steps of `importBatch`.
    let importStart = ContinuousClock.now
    let imported = try await store.importBundle(at: bundle)
    let importTime = ContinuousClock.now - importStart
    #expect(imported.notebook.pageCount == 500)
    func stampTimes(batch: Int) async throws -> [Duration] {
        let staging = root.appending(path: "stage-\(batch)")
        let prepared = try await ExportFormat.prepareImport(bundle: bundle, notebookID: UUID(), staging: staging) { _, _ in }
        var n = prepared.notebook
        store.sync.didCreate(&n)
        let doc = NotebookDocument(packageURL: staging, notebook: n, onSave: { _ in })
        doc.tracker = store.sync
        var times: [Duration] = []
        for start in stride(from: 0, to: prepared.pages.count, by: batch) {
            let t = ContinuousClock.now
            try doc.appendImportedPages(Array(prepared.pages[start..<min(start + batch, prepared.pages.count)]))
            times.append(ContinuousClock.now - t)
        }
        return times
    }
    let whole = try await stampTimes(batch: 500)[0]
    let worstBatch = try await stampTimes(batch: LibraryStore.importBatch).max()!
    print("[bench] import 500-page bundle: \(importTime) total; main-actor stamping \(whole) in one step,"
          + " worst step of \(LibraryStore.importBatch) pages \(worstBatch)")
    #expect(importTime < .seconds(60))
}

// MARK: Unreadable pages and staged import (ADR-023)

/// A 5-page notebook with one stroke per page; page 4's file is damaged on disk.
@MainActor
private func notebookWithBrokenPage4(_ store: LibraryStore) throws -> (id: UUID, broken: UUID) {
    let doc = try store.inkedNotebook("Broken", pages: 5)
    let broken = doc.notebook.pages[3].id
    try Data("{ not json".utf8).write(to: Layout.pageFile(doc.packageURL, broken))
    return (doc.notebook.id, broken)
}

@Test @MainActor func exportsCarryOnPastAnUnreadablePageOnlyWhenAsked() async throws {
    let store = try freshStore(), root = store.rootURL
    let (id, broken) = try notebookWithBrokenPage4(store)
    let source = try store.exportSource(id)
    let reported = Reports()

    // Without the callback: strict, as before, and nothing is left at the destination.
    let strict = root.appending(path: "strict.pdf")
    await #expect(throws: StorageError.corruptPage(broken)) { try await NotebookExporter.exportPDF(source, to: strict) }
    #expect(!FileManager.default.fileExists(atPath: strict.path))
    let out = try emptyFolder()
    await #expect(throws: StorageError.corruptPage(broken)) { try await NotebookExporter.exportBundle(source, into: out) }

    // PDF: every page is there; page 4 has only its paper.
    let pdfURL = root.appending(path: "Broken.pdf")
    try await NotebookExporter.exportPDF(source, to: pdfURL, onUnreadablePage: reported.add)
    #expect(reported.take() == [4])
    #expect(CGPDFDocument(pdfURL as CFURL)?.numberOfPages == 5)

    // A range reports notebook page numbers, not positions in the range.
    try await NotebookExporter.exportPDF(source, pages: 2..<4, to: pdfURL, onUnreadablePage: reported.add)
    #expect(reported.take() == [4])

    // Bundle: the page is blank and marked; the manifest lists it. Other pages are untouched.
    let bundle = try await NotebookExporter.exportBundle(source, into: out, onUnreadablePage: reported.add)
    #expect(reported.take() == [4])
    let manifest = try readJSON(bundle.appending(path: "manifest.json"))
    #expect(manifest["unreadablePages"] as? [Int] == [4] && manifest["formatVersion"] as? Int == 2)
    let page4 = try readJSON(bundle.appending(path: "pages/4.json"))
    #expect(page4["unreadable"] as? Bool == true && (page4["elements"] as? [Any])?.isEmpty == true)
    let page3 = try readJSON(bundle.appending(path: "pages/3.json"))
    #expect(page3["unreadable"] == nil && (page3["elements"] as? [Any])?.count == 1)

    // Import makes page 4 blank and reports it.
    let result = try await store.importBundle(at: bundle)
    #expect(result.unreadablePages == [4] && result.notebook.pageCount == 5)
    let doc = try store.openNotebook(result.notebook.id)
    #expect(try doc.notebook.pages.map { try doc.content(for: $0.id).elements.count } == [1, 1, 1, 0, 1])

    // Disk errors still fail even with the callback: the destination folder is gone.
    let missing = root.appending(path: "no-such-folder/x.pdf")
    await #expect(throws: (any Error).self) { try await NotebookExporter.exportPDF(source, to: missing, onUnreadablePage: reported.add) }
}

/// PR #43: a Margin bundle of some pages used to copy every recording, flashcard and the whole backing PDF,
/// exposing the pages left out. Partial bundles are refused and leave nothing behind; the whole notebook still works.
@Test @MainActor func partialBundleExportIsRefusedAndWritesNothing() async throws {
    let store = try freshStore()
    let (id, _) = try notebookWithBrokenPage4(store)
    let source = try store.exportSource(id)
    let out = try emptyFolder()
    for ids in [[source.notebook.pages[0].id], source.notebook.pages.prefix(3).map(\.id)] {
        let partial = source.restricted(to: Set(ids))
        #expect(partial.isRestricted)
        await #expect(throws: ExportError.restrictedBundle) {
            try await NotebookExporter.exportBundle(partial, into: out, onUnreadablePage: { _ in })
        }
        #expect(try names(in: out).isEmpty)
    }
    #expect(!ExportKind.bundle.allowsPageSubset && ExportKind.pdf.allowsPageSubset && ExportKind.image.allowsPageSubset)
    // Every page chosen is the whole notebook, not a partial one.
    let whole = source.restricted(to: Set(source.notebook.pages.map(\.id)))
    #expect(!whole.isRestricted)
    let bundle = try await NotebookExporter.exportBundle(whole, into: out, onUnreadablePage: { _ in })
    #expect(try names(in: bundle.appending(path: "pages")).count == 5)
}

/// PR #43: exporting only damaged page 4 said "Page 1 couldn't be read". Warnings use notebook page numbers.
@Test @MainActor func partialExportsReportNotebookPageNumbers() async throws {
    let store = try freshStore(), root = store.rootURL
    let (id, broken) = try notebookWithBrokenPage4(store)
    let whole = try store.exportSource(id)
    let reported = Reports()
    let only = whole.restricted(to: [broken])
    #expect(only.originalPageNumbers?[broken] == 4)
    try await NotebookExporter.exportPDF(only, to: root.appending(path: "one.pdf"), onUnreadablePage: reported.add)
    #expect(reported.take() == [4])
    let two = whole.restricted(to: [whole.notebook.pages[1].id, broken]).withoutPaperTemplate()
    _ = try await NotebookExporter.exportImages(two, named: "Two", into: root, maxPixelSize: 64, onUnreadablePage: reported.add)
    try await NotebookExporter.exportPDF(two, to: root.appending(path: "two.pdf"), onUnreadablePage: reported.add)
    #expect(reported.take() == [4, 4])
}

/// What a failed or cancelled import must leave: no notebook, no staging, no records for its zone, no purge.
@MainActor
func expectNoTraceOfImport(_ store: LibraryStore, notebooksBefore: Int, pendingBefore: Set<RecordKey>,
                                   sourceLocation: SourceLocation = #_sourceLocation) throws {
    #expect(store.notebooks.count == notebooksBefore, sourceLocation: sourceLocation)
    let dir = try names(in: Layout.notebooksDir(store.rootURL))
    #expect(dir.filter { $0.hasPrefix(".import-") }.isEmpty, sourceLocation: sourceLocation)
    #expect(dir.count == notebooksBefore, sourceLocation: sourceLocation)
    #expect(store.sync.pending == pendingBefore, sourceLocation: sourceLocation)
    #expect(store.purged.isEmpty && !store.sync.pending.contains { $0.kind == .purge }, sourceLocation: sourceLocation)
    // And from disk, through a fresh store.
    let again = try freshStore(store.rootURL)
    #expect(again.sync.pending == pendingBefore && again.notebooks.count == notebooksBefore, sourceLocation: sourceLocation)
}

@Test @MainActor func importRunsOffTheMainActorAndCancelLeavesNoTrace() async throws {
    let store = try freshStore()
    let doc = try store.inkedNotebook("Six", pages: 6)
    let out = try emptyFolder()
    let bundle = try await NotebookExporter.exportBundle(try store.exportSource(doc.notebook.id), into: out)
    let pendingBefore = store.sync.pending, before = store.notebooks.count

    // Cancelled after page 3: decoding stops at the next page.
    let calls = Reports(), onMain = Mutex(false)
    let result = await Task {
        try await store.importBundle(at: bundle) { done, total in
            if pthread_main_np() != 0 { onMain.withLock { $0 = true } }
            calls.add(done)
            #expect(total == 6)
            if done == 3 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }.result
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(calls.take() == [1, 2, 3])
    #expect(!onMain.withLock { $0 })
    try expectNoTraceOfImport(store, notebooksBefore: before, pendingBefore: pendingBefore)

    // A failure after the notebook was stamped (its records were pending): they are cleared, nothing is purged.
    store.importFault = { if $0 == "beforeMove" { throw CocoaError(.fileWriteOutOfSpace) } }
    await #expect(throws: CocoaError.self) { try await store.importBundle(at: bundle) }
    try expectNoTraceOfImport(store, notebooksBefore: before, pendingBefore: pendingBefore)

    // Without the fault it works, and progress came off the main actor. A send while it is still in staging leaves
    // its keys pending (reading them as gone would clear them, and the notebook would never reach other devices).
    var staged: Set<RecordKey> = []
    store.importFault = { _ in
        staged = store.sync.pending.subtracting(pendingBefore)
        let built = store.outgoingRecords(for: staged)
        #expect(!staged.isEmpty && built.isEmpty, "nothing read as gone, nothing sent yet")
    }
    let ok = try await store.importBundle(at: bundle) { done, _ in calls.add(done) }
    #expect(calls.take() == Array(1...6) && ok.notebook.pageCount == 6 && ok.unreadablePages.isEmpty)
    #expect(store.sync.pending.contains(.notebook(ok.notebook.id)))
    #expect(staged.contains(.notebook(ok.notebook.id)) && staged.isSubset(of: store.sync.pending))
    #expect(store.outgoingRecords(for: staged).values.allSatisfy { $0 != nil }, "readable once in place")
}

@Test @MainActor func lateImportCancellationLeavesNoNotebookOrPendingRecords() async throws {
    let store = try freshStore()
    let notebook = try store.createNotebook(title: "Late cancel", coverColor: .black)
    let out = try emptyFolder()
    let bundle = try await NotebookExporter.exportBundle(try store.exportSource(notebook.id), into: out)
    let pending = store.sync.pending, count = store.notebooks.count
    for beforeMove in [false, true] {
        store.importFault = { point in
            if beforeMove && point == "beforeMove" { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let result = await Task {
            try await store.importBundle(at: bundle) { done, total in
                if !beforeMove && done == total { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.result
        #expect(throws: CancellationError.self) { try result.get() }
        try expectNoTraceOfImport(store, notebooksBefore: count, pendingBefore: pending)
    }
}

@Test @MainActor func cancelledImportRemovesTheTagsItMade() async throws {
    let root = try emptyFolder()
    let source = try freshStore(root.appending(path: "a"))
    let notebook = try source.createNotebook(title: "Tagged", coverColor: .black)
    try source.setTags(notebook.id, [try source.createTag(name: "Biology").id])
    let out = try emptyFolder()
    let bundle = try await NotebookExporter.exportBundle(try source.exportSource(notebook.id), into: out)
    let store = try freshStore(root.appending(path: "b"))
    let result = await Task {
        try await store.importBundle(at: bundle) { done, total in if done == total { withUnsafeCurrentTask { $0?.cancel() } } }
    }.result
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(store.notebooks.isEmpty && store.tags.isEmpty)
}

private func pdfDict(_ d: CGPDFDictionaryRef?, _ key: String) -> CGPDFDictionaryRef? {
    var out: CGPDFDictionaryRef?
    guard let d, CGPDFDictionaryGetDictionary(d, key, &out) else { return nil }
    return out
}

private func pdfString(_ d: CGPDFDictionaryRef?, _ key: String) -> String? {
    var s: CGPDFStringRef?
    guard let d, CGPDFDictionaryGetString(d, key, &s), let s, let cf = CGPDFStringCopyTextString(s) else { return nil }
    return cf as String
}

/// A classic PDF with the xref table worked out; `objects[i]` is object i + 1's body.
private func handMadePDF(_ objects: [String], root: Int = 1) -> Data {
    var s = "%PDF-1.4\n", offsets: [Int] = []
    for (i, body) in objects.enumerated() {
        offsets.append(s.utf8.count)
        s += "\(i + 1) 0 obj\n\(body)\nendobj\n"
    }
    let xref = s.utf8.count
    s += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for o in offsets { s += String(format: "%010d 00000 n \n", o) }
    s += "trailer\n<< /Size \(objects.count + 1) /Root \(root) 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    return Data(s.utf8)
}

@Test @MainActor func loadSweepsLeftoverImportStaging() throws {
    let store = try freshStore(), root = store.rootURL
    let leftover = Layout.notebooksDir(root).appending(path: ".import-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: Layout.pagesDir(leftover), withIntermediateDirectories: true)
    try store.load()
    #expect(!FileManager.default.fileExists(atPath: leftover.path))
}

// MARK: Links and outline in the PDF (ADR-025)

/// A link annotation read back from an exported PDF: its rect (PDF space, y up), the 1-based page its
/// destination is on, and the destination's /XYZ top when it has one.
private struct LinkAnnotation {
    var rect: CGRect
    var page: Int?
    var top: CGFloat?
}

/// A name or string object as text.
private func pdfText(_ obj: CGPDFObjectRef) -> String? {
    var name: UnsafePointer<CChar>?
    if CGPDFObjectGetValue(obj, .name, &name), let name { return String(cString: name) }
    var s: CGPDFStringRef?
    if CGPDFObjectGetValue(obj, .string, &s), let s, let text = CGPDFStringCopyTextString(s) { return text as String }
    return nil
}

/// `key` in a name tree (`/Names [key value …]`, `/Kids`).
private func nameTreeValue(_ node: CGPDFDictionaryRef, _ key: String, depth: Int = 0) -> CGPDFObjectRef? {
    guard depth < 16 else { return nil }
    var names: CGPDFArrayRef?
    if CGPDFDictionaryGetArray(node, "Names", &names), let names {
        var i = 0
        while i + 1 < CGPDFArrayGetCount(names) {
            var k: CGPDFObjectRef?
            var value: CGPDFObjectRef?
            let found: Bool = CGPDFArrayGetObject(names, i, &k) && k.flatMap { pdfText($0) } == key
            if found, CGPDFArrayGetObject(names, i + 1, &value), let value { return value }
            i += 2
        }
    }
    var kids: CGPDFArrayRef?
    guard CGPDFDictionaryGetArray(node, "Kids", &kids), let kids else { return nil }
    for i in 0..<CGPDFArrayGetCount(kids) {
        var kid: CGPDFDictionaryRef?
        if CGPDFArrayGetDictionary(kids, i, &kid), let kid, let hit = nameTreeValue(kid, key, depth: depth + 1) { return hit }
    }
    return nil
}

/// A named destination, from the catalog's /Dests dictionary or its /Names /Dests tree.
private func namedDestination(_ doc: CGPDFDocument, _ name: String) -> CGPDFObjectRef? {
    var obj: CGPDFObjectRef?
    if let dests = pdfDict(doc.catalog, "Dests"), CGPDFDictionaryGetObject(dests, name, &obj), let obj { return obj }
    guard let tree = pdfDict(pdfDict(doc.catalog, "Names"), "Dests") else { return nil }
    return nameTreeValue(tree, name)
}

/// The page (1-based) and /XYZ top of a destination: an array `[page /XYZ left top zoom]`, a dictionary with /D,
/// or a name to look up.
private func destination(_ doc: CGPDFDocument, _ obj: CGPDFObjectRef, depth: Int = 0) -> (page: Int, top: CGFloat?)? {
    guard depth < 4, doc.numberOfPages > 0 else { return nil }
    var array: CGPDFArrayRef?
    if CGPDFObjectGetValue(obj, .array, &array), let array {
        var pageDict: CGPDFDictionaryRef?
        guard CGPDFArrayGetDictionary(array, 0, &pageDict), let pageDict else { return nil }
        guard let n = (1...doc.numberOfPages).first(where: { doc.page(at: $0)?.dictionary == pageDict }) else { return nil }
        var kind: UnsafePointer<CChar>?
        var top: CGPDFReal = 0
        let isXYZ: Bool = CGPDFArrayGetName(array, 1, &kind) && kind.map { String(cString: $0) } == "XYZ"
        let hasTop: Bool = isXYZ && CGPDFArrayGetNumber(array, 3, &top)
        return (page: n, top: hasTop ? top : nil)
    }
    var dict: CGPDFDictionaryRef?
    if CGPDFObjectGetValue(obj, .dictionary, &dict), let dict {
        var d: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dict, "D", &d), let d else { return nil }
        return destination(doc, d, depth: depth + 1)
    }
    guard let name = pdfText(obj), let target = namedDestination(doc, name) else { return nil }
    return destination(doc, target, depth: depth + 1)
}

/// Every /Subtype /Link annotation on page `n`, with its /Dest (or /A /D) resolved.
private func linkAnnotations(_ doc: CGPDFDocument, page n: Int) -> [LinkAnnotation] {
    var annots: CGPDFArrayRef?
    guard let dict = doc.page(at: n)?.dictionary, CGPDFDictionaryGetArray(dict, "Annots", &annots), let annots else { return [] }
    var out: [LinkAnnotation] = []
    for i in 0..<CGPDFArrayGetCount(annots) {
        var a: CGPDFDictionaryRef?
        var subtype: UnsafePointer<CChar>?
        var r: CGPDFArrayRef?
        guard CGPDFArrayGetDictionary(annots, i, &a), let a, CGPDFDictionaryGetName(a, "Subtype", &subtype), let subtype,
              String(cString: subtype) == "Link", CGPDFDictionaryGetArray(a, "Rect", &r), let r else { continue }
        var v: [CGFloat] = []
        for k in 0..<4 {
            var x: CGPDFReal = 0
            _ = CGPDFArrayGetNumber(r, k, &x)
            v.append(x)
        }
        let rect = CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1]))
        var dest: CGPDFObjectRef?
        if !CGPDFDictionaryGetObject(a, "Dest", &dest) {
            var action: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(a, "A", &action), let action { _ = CGPDFDictionaryGetObject(action, "D", &dest) }
        }
        let target: (page: Int, top: CGFloat?)? = dest.flatMap { destination(doc, $0) }
        out.append(LinkAnnotation(rect: rect, page: target?.page, top: target?.top))
    }
    return out
}

/// Four pages. Page 1 (Letter, with ink) links to page 3 (at a spot), to page 4 and to another notebook.
/// Page 2 is bookmarked "Chapter 2", page 3 (400 × 500, with ink) untitled, page 4 "Not exported".
private func navigationSource(in dir: URL) throws -> ExportSource {
    let nb = UUID(), other = UUID()
    let ids: [UUID] = (0..<4).map { _ in UUID() }
    let package = dir.appending(path: "\(nb.uuidString).margin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: Layout.pagesDir(package), withIntermediateDirectories: true)
    let toPage3 = PageLink(rect: CGRect(x: 100, y: 50, width: 120, height: 30),
                           target: LinkTarget(notebookID: nb, pageID: ids[2], rect: CGRect(x: 20, y: 100, width: 50, height: 50)))
    let toPage4 = PageLink(rect: CGRect(x: 100, y: 200, width: 120, height: 30), target: LinkTarget(notebookID: nb, pageID: ids[3]))
    let elsewhere = PageLink(rect: CGRect(x: 100, y: 300, width: 120, height: 30), target: LinkTarget(notebookID: other, pageID: UUID()))
    var n = Notebook(id: nb, title: "Navigation")
    n.insertPage(PageInfo(id: ids[0], size: .letter, links: [toPage3, toPage4, elsewhere]))
    var p2 = PageInfo(id: ids[1], size: .a4)
    p2.bookmark = "Chapter 2"
    var p3 = PageInfo(id: ids[2], size: PageSize(width: 400, height: 500))
    p3.bookmark = ""
    var p4 = PageInfo(id: ids[3])
    p4.bookmark = "Not exported"
    n.insertPage(p2)
    n.insertPage(p3)
    n.insertPage(p4)
    let line: [StrokePoint] = [StrokePoint(x: 30, y: 400), StrokePoint(x: 90, y: 420)]
    for id in [ids[0], ids[2]] {
        let ink = PageContent(pageID: id, elements: [.stroke(Stroke(tool: .pen, color: .black, width: 4, points: line))])
        try Layout.write(ink, to: Layout.pageFile(package, id))
    }
    return ExportSource(notebook: n, packageURL: package, tagNames: [:], folderNames: [:], notebookTitles: [nb: "Navigation"])
}

@Test func pdfLinksJumpToExportedPagesAndBookmarksMakeTheOutline() async throws {
    let root = try emptyFolder()
    let out = root.appending(path: "nav.pdf")
    try await NotebookExporter.exportPDF(try navigationSource(in: root), pages: 0..<3, to: out)
    let doc = try #require(CGPDFDocument(out as CFURL))
    #expect(doc.numberOfPages == 3)

    // Page 1: only the link to page 3 (page 4 and the other notebook aren't in this PDF). PDF space is y up:
    // the anchor 50–80 pt from the top of a 792 pt page sits at y 712.
    let links = linkAnnotations(doc, page: 1)
    #expect(links.count == 1)
    let link = try #require(links.first)
    #expect(abs(link.rect.minX - 100) < 0.5 && abs(link.rect.minY - 712) < 0.5, "\(link.rect)")
    #expect(abs(link.rect.width - 120) < 0.5 && abs(link.rect.height - 30) < 0.5, "\(link.rect)")
    #expect(link.page == 3)
    if let top = link.top { #expect(abs(top - 400) < 0.5) }   // the target spot: 100 pt below the top of a 500 pt page
    #expect(linkAnnotations(doc, page: 2).isEmpty && linkAnnotations(doc, page: 3).isEmpty)

    // The outline: bookmarks in page order, the untitled one named by its page, page 4's left out.
    let first = pdfDict(pdfDict(doc.catalog, "Outlines"), "First")
    #expect(pdfString(first, "Title") == "Chapter 2")
    let expected = [OutlineItem(title: "Chapter 2", pageIndex: 1), OutlineItem(title: "Page 3", pageIndex: 2)]
    #expect(PDFOutline.items(in: doc) == expected)
}

@Test @MainActor func pdfExportKeepsTheImportedPDFsOutlineForExportedPages() async throws {
    let store = try freshStore(), root = store.rootURL
    // Intro (page 1), Part (page 2) > Section (page 3).
    let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> >>"
    let objects: [String] = [
        "<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R >>",
        "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>",
        page, page, page,
        "<< /Type /Outlines /First 7 0 R /Last 8 0 R /Count 3 >>",
        "<< /Title (Intro) /Parent 6 0 R /Next 8 0 R /Dest [3 0 R /Fit] >>",
        "<< /Title (Part) /Parent 6 0 R /Prev 7 0 R /First 9 0 R /Last 9 0 R /Count 1 /Dest [4 0 R /Fit] >>",
        "<< /Title (Section) /Parent 8 0 R /Dest [5 0 R /Fit] >>",
    ]
    let summary = try store.importPDF(data: handMadePDF(objects), title: "Book")
    let doc = try store.openNotebook(summary.id)
    let blank = try doc.addPage()
    try doc.setBookmark("Skipped", forPage: doc.notebook.pages[0].id)
    try doc.setBookmark("Mine", forPage: doc.notebook.pages[1].id)
    try doc.setBookmark("", forPage: blank.id)
    #expect(doc.notebook.pages.count == 4 && doc.notebook.pages.last?.id == blank.id)
    let expected: [OutlineItem] = [
        OutlineItem(title: "Mine", pageIndex: 0),   // a bookmark comes first on its page
        OutlineItem(title: "Part", pageIndex: 0, children: [OutlineItem(title: "Section", pageIndex: 1)]),
        OutlineItem(title: "Page 4", pageIndex: 2),   // numbered in the notebook, not in the PDF
    ]
    // Pages 2–4: Intro's page and the "Skipped" bookmark aren't exported.
    let out = root.appending(path: "book.pdf")
    try await NotebookExporter.exportPDF(try store.exportSource(summary.id), pages: 1..<4, to: out)
    let exported = try #require(CGPDFDocument(out as CFURL))
    #expect(exported.numberOfPages == 3)
    #expect(PDFOutline.items(in: exported) == expected)
}

@Test func pdfNavigationSkipsUnclickableAnchorsAndKeepsTargetsOnThePage() {
    let flipped = PDFNavigation.pdfRect(CGRect(x: 10, y: 20, width: 30, height: 40), pageHeight: 100)
    #expect(flipped == CGRect(x: 10, y: 40, width: 30, height: 40))
    #expect(PDFNavigation.pdfRect(CGRect(x: 10, y: 20, width: 0, height: 5), pageHeight: 100) == nil)
    #expect(PDFNavigation.pdfRect(CGRect(x: CGFloat.nan, y: 20, width: 5, height: 5), pageHeight: 100) == nil)
    let box = CGRect(x: 0, y: 0, width: 200, height: 100)
    #expect(PDFNavigation.pdfPoint(nil, in: box) == CGPoint(x: 0, y: 100))
    #expect(PDFNavigation.pdfPoint(CGRect(x: 20, y: 30, width: 1, height: 1), in: box) == CGPoint(x: 20, y: 70))
    #expect(PDFNavigation.pdfPoint(CGRect(x: -5, y: 500, width: 1, height: 1), in: box) == CGPoint(x: 0, y: 0))
}
