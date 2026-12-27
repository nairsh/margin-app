import CoreGraphics
import CoreText
import Foundation
import Synchronization
import Testing
@testable import MarginCore

extension PDFPageRenderer {
    /// Tile rects (page points) covering a page at `scale`, row by row from the top left.
    /// Each is `tilePixels` square in pixels except along the right and bottom edges.
    static func tileRects(pageSize: PageSize, scale: CGFloat, tilePixels: Int = 512) -> [CGRect] {
        guard scale > 0, scale.isFinite, tilePixels > 0, pageSize.width > 0, pageSize.height > 0 else { return [] }
        let step = CGFloat(tilePixels) / scale
        var rects: [CGRect] = []
        var y: CGFloat = 0
        while y < pageSize.height {
            var x: CGFloat = 0
            while x < pageSize.width {
                rects.append(CGRect(x: x, y: y, width: min(step, pageSize.width - x), height: min(step, pageSize.height - y)))
                x += step
            }
            y += step
        }
        return rects
    }
}

// MARK: Generating PDFs

private func rectData(_ r: CGRect) -> CFData { withUnsafeBytes(of: r) { Data($0) } as CFData }

/// One page to generate. `rotate` (0, 90, 180 or 270) sets /Rotate, which CGContext can't write: we add a tiny
/// ArtBox as a marker and swap it for "/Rotate N" in place (same length, so the xref offsets stay valid).
struct Spec {
    var media = CGRect(x: 0, y: 0, width: 400, height: 200)
    var crop: CGRect?
    var rotate = 0
}

private let rotateMarkers: [Int: (side: CGFloat, old: String, new: String)] = [
    90: (1, "/ArtBox [0 0 1 1]", "/Rotate 90       "),
    270: (2, "/ArtBox [0 0 2 2]", "/Rotate 270      "),
    180: (3, "/ArtBox [0 0 3 3]", "/Rotate 180      "),
]

private func replaceAll(_ data: inout Data, _ old: String, _ new: String) {
    precondition(old.utf8.count == new.utf8.count)
    while let r = data.range(of: Data(old.utf8)) { data.replaceSubrange(r, with: Data(new.utf8)) }
}

func makePDF(_ specs: [Spec], auxiliaryInfo: [CFString: Any]? = nil, draw: (CGContext, Int) -> Void = { _, _ in }) -> Data {
    let out = NSMutableData()
    var box = specs.first?.media ?? .zero
    let ctx = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, auxiliaryInfo as CFDictionary?)!
    for (i, s) in specs.enumerated() {
        var info: [CFString: Any] = [kCGPDFContextMediaBox: rectData(s.media)]
        if let crop = s.crop { info[kCGPDFContextCropBox] = rectData(crop) }
        if let m = rotateMarkers[s.rotate] { info[kCGPDFContextArtBox] = rectData(CGRect(x: 0, y: 0, width: m.side, height: m.side)) }
        ctx.beginPDFPage(info as CFDictionary)
        draw(ctx, i)
        ctx.endPDFPage()
    }
    ctx.closePDF()
    var data = out as Data
    for m in rotateMarkers.values { replaceAll(&data, m.old, m.new) }
    return data
}

/// The orientation fixture. Media 400x200 with crop (100, 50, 200, 100), so pages show as 200x100
/// (or 100x200 with /Rotate 90 or 270). A red marker sits near the crop box's bottom-left
/// (crop-local x 10...30, y 10...20, y up); a blue rect is inside the media box but outside the crop box,
/// so it must never show.
private let cropped = Spec(crop: CGRect(x: 100, y: 50, width: 200, height: 100))
private let croppedRotated = Spec(crop: CGRect(x: 100, y: 50, width: 200, height: 100), rotate: 90)
private let croppedRotated270 = Spec(crop: CGRect(x: 100, y: 50, width: 200, height: 100), rotate: 270)

private func drawMarkers(_ ctx: CGContext, _: Int) {
    ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 110, y: 60, width: 20, height: 10))
    ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    ctx.fill(CGRect(x: 10, y: 10, width: 60, height: 180))
}

/// Pages: [cropped, cropped + /Rotate 90, plain US Letter, cropped + /Rotate 270].
private let fixturePDF = makePDF([cropped, croppedRotated, Spec(media: CGRect(x: 0, y: 0, width: 612, height: 792)), croppedRotated270],
                                 draw: drawMarkers)

/// 500 US Letter pages with 30 lines of text and a few shapes each.
let bigPDF: Data = {
    makePDF(Array(repeating: Spec(media: CGRect(x: 0, y: 0, width: 612, height: 792)), count: 500)) { ctx, i in
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 50, y: 742, width: 512, height: 20))
        for l in 0..<30 {
            let text = "Page \(i + 1), line \(l + 1): the quick brown fox jumps over the lazy dog 0123456789."
            ctx.textPosition = CGPoint(x: 50, y: 710 - CGFloat(l) * 20)
            CTLineDraw(textLine(text, size: 11), ctx)
        }
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.stroke(CGRect(x: 40, y: 40, width: 532, height: 712))
    }
}()

// MARK: Helpers

/// Writes `data` to a temp file, like an asset in a package.
func assetFile(_ data: Data) throws -> (URL, AssetRef.ID) {
    let url = testTempURL("MarginPDFTests", suffix: ".pdf", isDirectory: false)
    try data.write(to: url)
    return (url, AssetRef(data: data, kind: .pdf).id)
}

/// RGBA8 copy of an image. Row 0 is the top.
private struct Pixels {
    let width: Int, height: Int
    private var bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width; height = image.height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        let (w, h) = (width, height)
        bytes.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    func rgb(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let i = (y * width + x) * 4
        return (bytes[i], bytes[i + 1], bytes[i + 2])
    }

    func isRed(_ x: Int, _ y: Int) -> Bool { let p = rgb(x, y); return p.r > 200 && p.g < 80 && p.b < 80 }
    func isWhite(_ x: Int, _ y: Int) -> Bool { let p = rgb(x, y); return p.r > 245 && p.g > 245 && p.b > 245 }

    var hasBlue: Bool {
        stride(from: 0, to: bytes.count, by: 4).contains { bytes[$0 + 2] > 150 && bytes[$0] < 100 && bytes[$0 + 1] < 100 }
    }
    var nonWhiteCount: Int {
        stride(from: 0, to: bytes.count, by: 4).count { bytes[$0] < 240 || bytes[$0 + 1] < 240 || bytes[$0 + 2] < 240 }
    }
}

private func ms(since start: ContinuousClock.Instant) -> Double {
    ms(ContinuousClock.now - start)
}

/// (phys_footprint, compressed) in MB.
func memoryMB() ->(footprint: Double, compressed: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return (-1, -1) }
    return (Double(info.phys_footprint) / 1_048_576, Double(info.compressed) / 1_048_576)
}

// MARK: Fixture sanity

@Test func fixturePatchesApplied() throws {
    let doc = try #require(CGPDFDocument(CGDataProvider(data: fixturePDF as CFData)!))
    #expect(doc.numberOfPages == 4)
    #expect(doc.page(at: 1)?.rotationAngle == 0)
    #expect(doc.page(at: 2)?.rotationAngle == 90)
    #expect(doc.page(at: 4)?.rotationAngle == 270)
}

// MARK: Import

@Test @MainActor func importCreatesOnePagePerPDFPageWithShownSizes() throws {
    let store = try freshStore(), root = store.rootURL
    let summary = try store.importPDF(data: fixturePDF, title: "Paper")
    #expect(summary.pageCount == 4)
    #expect(summary.title == "Paper")

    let doc = try store.openNotebook(summary.id)
    let pages = doc.notebook.pages
    #expect(pages.map(\.size) == [PageSize(width: 200, height: 100), PageSize(width: 100, height: 200), .letter,
                                  PageSize(width: 100, height: 200)])
    #expect(pages.map { $0.pdfBacking?.pageIndex } == [0, 1, 2, 3])
    let assetID = AssetRef(data: fixturePDF, kind: .pdf).id
    #expect(pages.allSatisfy { $0.pdfBacking?.assetID == assetID && $0.paper == .blank })
    #expect(doc.notebook.defaultPageSize == PageSize(width: 200, height: 100))
    // Stored byte for byte; no page files written.
    #expect(try Data(contentsOf: doc.assetURL(assetID)) == fixturePDF)
    #expect(try FileManager.default.contentsOfDirectory(atPath: Layout.pagesDir(doc.packageURL).path).isEmpty)

    // Survives a relaunch.
    let reloaded = try freshStore(root)
    #expect(try reloaded.openNotebook(summary.id).notebook.pages == pages)
}

@Test @MainActor func importIntoFolder() throws {
    let store = try freshStore()
    let folder = try store.createFolder(name: "Papers")
    let summary = try store.importPDF(data: fixturePDF, title: "In folder", folderID: folder.id)
    #expect(store.notebooks(inFolder: folder.id).map(\.id) == [summary.id])
}

@Test @MainActor func badPDFsAreRejectedAndNothingIsWritten() throws {
    let store = try freshStore(), root = store.rootURL
    _ = try store.createNotebook(title: "Existing", coverColor: .black)
    let indexBefore = try Data(contentsOf: root.appending(path: "index.bin"))
    let packagesBefore = try FileManager.default.contentsOfDirectory(atPath: Layout.notebooksDir(root).path)

    let locked = makePDF([Spec()], auxiliaryInfo: [kCGPDFContextUserPassword: "pw", kCGPDFContextOwnerPassword: "pw"])
    // An empty page tree: CoreGraphics refuses to open it at all, so it is `.unreadable`
    // (`.noPages` is the backstop in case some PDF ever opens with zero pages).
    var noPages = makePDF([Spec()])
    replaceAll(&noPages, "/Count 1 /Kids [ 1 0 R ]", "/Count 0 /Kids [       ]")

    let cases: [(Data, PDFError)] = [
        (Data(), .unreadable),
        (Data("not a pdf at all".utf8), .unreadable),
        (Data(repeating: 0, count: 4096), .unreadable),
        (locked, .passwordProtected),
        (noPages, .unreadable),
    ]
    for (data, error) in cases {
        #expect(throws: error) { try store.importPDF(data: data, title: "Bad") }
    }
    #expect(store.notebooks.count == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: Layout.notebooksDir(root).path) == packagesBefore)
    #expect(try Data(contentsOf: root.appending(path: "index.bin")) == indexBefore)

    // Same through an open document: no pages, no asset, no undo entry, nothing dirty.
    let doc = try store.openNotebook(store.notebooks[0].id)
    for (data, error) in cases {
        #expect(throws: error) { try doc.insertPDFPages(data: data, at: 0) }
    }
    #expect(doc.notebook.pages.count == 1)
    #expect(!doc.canUndo)
    #expect(!doc.hasUnsavedChanges)
    #expect(try FileManager.default.contentsOfDirectory(atPath: Layout.assetsDir(doc.packageURL).path).isEmpty)
}

@Test @MainActor func ownerPasswordOnlyPDFIsAccepted() throws {
    // Print/copy limits only: opens without a password, so it renders and is accepted.
    let restricted = makePDF([Spec()], auxiliaryInfo: [kCGPDFContextOwnerPassword: "pw", kCGPDFContextAllowsPrinting: false])
    #expect(try #require(CGPDFDocument(CGDataProvider(data: restricted as CFData)!)).isEncrypted)
    #expect(try freshStore().importPDF(data: restricted, title: "Restricted").pageCount == 1)
}

@Test @MainActor func samePDFIsStoredOnceAndNeverModified() throws {
    let store = try freshStore()
    let summary = try store.importPDF(data: fixturePDF, title: "Twice")
    let doc = try store.openNotebook(summary.id)
    let added = try doc.insertPDFPages(data: fixturePDF, at: 0)
    #expect(added.count == 4)
    #expect(doc.notebook.pages.count == 8)
    let assets = try FileManager.default.contentsOfDirectory(atPath: Layout.assetsDir(doc.packageURL).path)
    let assetID = AssetRef(data: fixturePDF, kind: .pdf).id
    #expect(assets == [assetID])

    // Milestone M2 acceptance: annotating never touches the original.
    try doc.apply(.add([.stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 1, y: 1), StrokePoint(x: 50, y: 50)]))]),
                  to: doc.notebook.pages[1].id)
    try doc.save()
    let stored = try Data(contentsOf: doc.assetURL(assetID))
    #expect(stored == fixturePDF)
    #expect(AssetRef(data: stored, kind: .pdf).id == assetID)
}

@Test @MainActor func insertPDFPagesIsOneUndoStep() throws {
    let store = try freshStore()
    let (doc, blank) = try store.newNotebook("Mixed")
    try doc.save()

    let inserted = try doc.insertPDFPages(data: fixturePDF, at: 1)
    #expect(doc.notebook.pages.map(\.id) == [blank] + inserted.map(\.id))
    #expect(inserted.map { $0.pdfBacking?.pageIndex } == [0, 1, 2, 3])

    try doc.undo()
    #expect(doc.notebook.pages.map(\.id) == [blank])
    #expect(!doc.canUndo)
    try doc.redo()
    #expect(doc.notebook.pages.map(\.id) == [blank] + inserted.map(\.id))
    try doc.undo()
    try doc.redo()

    // Undo/redo of empty pages must not write a page file for each of them.
    try doc.save()
    #expect(doc.pageWriteCount == 0)

    // Inserting in the middle keeps order; out-of-range index appends.
    let appended = try doc.insertPDFPages(data: makePDF([Spec()]), at: 99)
    #expect(doc.notebook.pages.last?.id == appended[0].id)
}

// MARK: Rendering

@Test func tilesLandInTheRightPlaceForCropAndRotation() throws {
    let (url, id) = try assetFile(fixturePDF)
    let renderer = PDFPageRenderer()

    // Cropped page, shown 200x100: the marker is at x 10...30, y 80...90 (y down).
    let flat = Pixels(try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: 0), assetURL: url,
                                              rect: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 2))
    #expect((flat.width, flat.height) == (400, 200))
    #expect(flat.isRed(40, 170))
    #expect(flat.isWhite(40, 30))     // flipped vertically
    #expect(flat.isWhite(360, 170))   // flipped horizontally
    #expect(!flat.hasBlue)            // outside the crop box

    // Rotated 90° clockwise, shown 100x200: bottom-left moves to top-left, marker at x 10...20, y 10...30.
    let turned = Pixels(try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: 1), assetURL: url,
                                                rect: CGRect(x: 0, y: 0, width: 100, height: 200), scale: 2))
    #expect((turned.width, turned.height) == (200, 400))
    #expect(turned.isRed(30, 40))
    #expect(turned.isWhite(170, 360))  // where 270° would put it
    #expect(turned.isWhite(30, 360))   // where a missing flip would put it
    #expect(!turned.hasBlue)

    // Rotated 270° clockwise, shown 100x200: bottom-left moves to bottom-right, marker at x 80...90, y 170...190.
    let back = Pixels(try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: 3), assetURL: url,
                                              rect: CGRect(x: 0, y: 0, width: 100, height: 200), scale: 2))
    #expect((back.width, back.height) == (200, 400))
    #expect(back.isRed(170, 360))
    #expect(back.isWhite(30, 40))      // where 90° puts it
    #expect(!back.hasBlue)

    // Rotated 180°, shown 200x100: point-mirrored, marker at x 170...190, y 10...20.
    // Own PDF so the shared fixture's page count stays 4.
    let (url180, id180) = try assetFile(makePDF([Spec(crop: CGRect(x: 100, y: 50, width: 200, height: 100), rotate: 180)],
                                                draw: drawMarkers))
    let flipped = Pixels(try renderer.renderTile(PDFPageRef(assetID: id180, pageIndex: 0), assetURL: url180,
                                                 rect: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 2))
    #expect((flipped.width, flipped.height) == (400, 200))
    #expect(flipped.isRed(360, 30))
    #expect(flipped.isWhite(40, 170))   // upright position
    #expect(flipped.isWhite(40, 30))    // where a missing horizontal flip would put it
    #expect(flipped.isWhite(360, 170))  // where a missing vertical flip would put it
    #expect(!flipped.hasBlue)

    // A sub-tile: rect (0, 60, 50, 40) at 4x. Marker at tile-local x 10...30, y 20...30.
    let tile = Pixels(try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: 0), assetURL: url,
                                              rect: CGRect(x: 0, y: 60, width: 50, height: 40), scale: 4))
    #expect((tile.width, tile.height) == (200, 160))
    #expect(tile.isRed(80, 100))
    #expect(tile.isWhite(180, 20))
}

@Test func standardTilesAre512Pixels() throws {
    let (url, id) = try assetFile(fixturePDF)
    let rects = PDFPageRenderer.tileRects(pageSize: .letter, scale: 2)
    #expect(rects.count == 3 * 4)  // 1224 x 1584 px
    let image = try PDFPageRenderer().renderTile(PDFPageRef(assetID: id, pageIndex: 2), assetURL: url, rect: rects[0], scale: 2)
    #expect((image.width, image.height) == (512, 512))
    let corner = try PDFPageRenderer().renderTile(PDFPageRef(assetID: id, pageIndex: 2), assetURL: url, rect: rects.last!, scale: 2)
    #expect((corner.width, corner.height) == (1224 - 1024, 1584 - 1536))
}

@Test func renderErrorsAreTyped() throws {
    let (url, id) = try assetFile(fixturePDF)
    let renderer = PDFPageRenderer()
    #expect(throws: PDFError.pageNotFound(4)) {
        try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: 4), assetURL: url, rect: CGRect(x: 0, y: 0, width: 10, height: 10), scale: 1)
    }
    for scale in [0, -1, .nan, .infinity, 1000] as [CGFloat] {
        #expect(throws: PDFError.invalidRenderSize) {
            try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: 0), assetURL: url, rect: CGRect(x: 0, y: 0, width: 100, height: 100), scale: scale)
        }
    }
    #expect(throws: (any Error).self) { try renderer.preview(PDFPageRef(assetID: "missing", pageIndex: 0), assetURL: url.appending(path: "nope"), maxPixelSize: 10) }
}

@Test func previewAndThumbnailDrawThePDFUnderTheInk() throws {
    let (url, id) = try assetFile(fixturePDF)
    let renderer = PDFPageRenderer()
    let ref = PDFPageRef(assetID: id, pageIndex: 1)

    let preview = Pixels(try renderer.preview(ref, assetURL: url, maxPixelSize: 100))
    #expect((preview.width, preview.height) == (50, 100))
    #expect(preview.isRed(7, 10))

    // Rotated page (100x200), with a black stroke on top in the bottom half.
    let page = PageInfo(size: PageSize(width: 100, height: 200), pdfBacking: ref)
    let ink = Stroke(tool: .pen, color: .black, width: 8, points: [StrokePoint(x: 10, y: 150), StrokePoint(x: 90, y: 150)])
    let content = PageContent(pageID: page.id, elements: [.stroke(ink)])
    let thumb = Pixels(try #require(PageRenderer.thumbnail(page: page, content: content, maxPixelSize: 100,
                                                           pdf: { try? renderer.document($0, at: url) })))
    #expect(thumb.isRed(7, 10))
    #expect(thumb.rgb(25, 75).r < 60)  // ink drawn over the page
    #expect(!thumb.hasBlue)

    // Without the hook the page is just paper and ink (old behaviour).
    let plain = Pixels(try #require(PageRenderer.thumbnail(page: page, content: content, maxPixelSize: 100)))
    #expect(plain.isWhite(7, 10))
}

@Test func documentCacheEvictsLeastRecentlyUsed() throws {
    let renderer = PDFPageRenderer(capacity: 2)
    let files = try (0..<3).map { _ in try assetFile(fixturePDF).0 }
    let a = try renderer.document("a", at: files[0])
    _ = try renderer.document("b", at: files[1])
    #expect(try renderer.document("a", at: files[0]) === a)  // hit, now most recent
    _ = try renderer.document("c", at: files[2])            // evicts b
    #expect(try renderer.document("a", at: files[0]) === a)
    try FileManager.default.removeItem(at: files[1])
    #expect(throws: (any Error).self) { try renderer.document("b", at: files[1]) }
    renderer.removeAll()
    #expect(try renderer.document("a", at: files[0]) !== a)
}

// MARK: Benchmarks (debug numbers; generous bounds)

@Test @MainActor func benchmarkImport500PagePDF() throws {
    let data = bigPDF
    let store = try freshStore()
    let start = ContinuousClock.now
    let summary = try store.importPDF(data: data, title: "Big")
    let t = ms(since: start)
    print("[bench] import 500-page PDF (\(data.count / 1024) KB): \(String(format: "%.1f", t)) ms")
    #expect(summary.pageCount == 500)
    #expect(t < 3000)
}

@Test func benchmarkFirstTileOfPage1And400() throws {
    let (url, id) = try assetFile(bigPDF)
    let rect = PDFPageRenderer.tileRects(pageSize: .letter, scale: 2)[0]
    var results: [String] = []
    for index in [0, 399] {
        let renderer = PDFPageRenderer()  // cold: includes opening the document
        let start = ContinuousClock.now
        let tile = try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: index), assetURL: url, rect: rect, scale: 2)
        let cold = ms(since: start)
        let warmStart = ContinuousClock.now
        _ = try renderer.renderTile(PDFPageRef(assetID: id, pageIndex: index), assetURL: url, rect: rect, scale: 2)
        let warm = ms(since: warmStart)
        #expect(Pixels(tile).nonWhiteCount > 1000)
        #expect(cold < 1000)
        results.append("page \(index + 1): \(String(format: "%.1f", cold)) ms cold, \(String(format: "%.1f", warm)) ms warm")
    }
    print("[bench] first 512px tile at 2x, " + results.joined(separator: "; "))
}

@Test func benchmark20TilesAt2x() throws {
    let (url, id) = try assetFile(bigPDF)
    let renderer = PDFPageRenderer()
    _ = try renderer.document(id, at: url)
    let rects = PDFPageRenderer.tileRects(pageSize: .letter, scale: 2)  // 12 per page
    let jobs = (0..<20).map { (PDFPageRef(assetID: id, pageIndex: $0 / rects.count), rects[$0 % rects.count]) }

    var start = ContinuousClock.now
    for (ref, rect) in jobs { _ = try renderer.renderTile(ref, assetURL: url, rect: rect, scale: 2) }
    let serial = ms(since: start)

    let rendered = Mutex(0)
    start = ContinuousClock.now
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
        let ok = (try? renderer.renderTile(jobs[i].0, assetURL: url, rect: jobs[i].1, scale: 2)) != nil
        rendered.withLock { if ok { $0 += 1 } }
    }
    let parallel = ms(since: start)
    print("[bench] 20 tiles 512px at 2x: \(String(format: "%.1f", serial)) ms serial, \(String(format: "%.1f", parallel)) ms concurrent")
    #expect(rendered.withLock { $0 } == 20)
    #expect(serial < 5000)
}

@Test func benchmarkPreviews500Pages() throws {
    let (url, id) = try assetFile(bigPDF)
    let renderer = PDFPageRenderer()
    let before = memoryMB()
    let start = ContinuousClock.now
    var firstScreen = 0.0
    var previews: [CGImage] = []
    for i in 0..<500 {
        previews.append(try renderer.preview(PDFPageRef(assetID: id, pageIndex: i), assetURL: url, maxPixelSize: 256))
        if i == 11 { firstScreen = ms(since: start) }
    }
    let total = ms(since: start)
    let after = memoryMB()
    print("[bench] 256px previews: first 12 in \(String(format: "%.1f", firstScreen)) ms, all 500 in \(String(format: "%.0f", total)) ms"
          + " (\(String(format: "%.2f", total / 500)) ms/page); with all 500 kept: footprint +\(String(format: "%.0f", after.footprint - before.footprint)) MB,"
          + " compressed +\(String(format: "%.0f", after.compressed - before.compressed)) MB, raw bitmaps \(previews.count * 256 * 198 * 4 / 1_048_576) MB")
    #expect(previews.count == 500)
    #expect(firstScreen < 1000)
    #expect(total < 30000)
}

@Test func pdfImportErrorsExplainThemselves() {
    #expect(PDFError.passwordProtected.localizedDescription == "This PDF requires a password. Export an unlocked copy and try again.")
    #expect(PDFError.unreadable.localizedDescription == "This file could not be read as a PDF. It may be damaged.")
    #expect(PDFError.noPages.localizedDescription == "This PDF has no pages.")
    #expect(PDFError.invalidRenderSize.errorDescription == nil)
}
