import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MarginCore

/// The middle value; one slow run doesn't move it.
private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    return try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
}

/// Draws one tile at 2x, as the canvas does.
private func drawTile(_ rect: CGRect, page: PageInfo, content: PageContent, images: [String: CGImage] = [:]) throws {
    let ctx = try bitmap(Int((rect.width * 2).rounded(.up)), Int((rect.height * 2).rounded(.up)))
    ctx.translateBy(x: 0, y: rect.height * 2)
    ctx.scaleBy(x: 2, y: -2)
    ctx.translateBy(x: -rect.minX, y: -rect.minY)
    PageRenderer.draw(page: page, content: content, in: ctx, rect: rect, image: { images[$0] })
}

/// A page-like picture: rows of dark marks on speckled paper, so it neither compresses to nothing nor draws for free.
private func busyImage(_ width: Int, _ height: Int, seed: Int) throws -> CGImage {
    let ctx = try bitmap(width, height)
    ctx.setFillColor(red: 0.96, green: 0.95, blue: 0.9, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    var state: Int = 7919 * (seed + 1)
    func next(_ limit: Int) -> Int {
        state = (state &* 1_103_515_245 &+ 12_345) & 0x7FFF_FFFF
        return (state >> 8) % limit
    }
    for i in 0..<30_000 {
        let speck: Bool = i % 3 != 0
        let shade: CGFloat = speck ? 0.8 + CGFloat(next(20)) / 100 : 0.1
        ctx.setFillColor(red: shade, green: shade, blue: shade, alpha: 1)
        let x: Int = next(width), y: Int = speck ? next(height) : next(height / 40) * 40
        ctx.fill(CGRect(x: x, y: y, width: speck ? 2 : 3 + next(8), height: speck ? 2 : 4 + next(16)))
    }
    return try #require(ctx.makeImage())
}

/// How long the main actor was busy in one go. It looks at the clock between everything else that runs there.
@MainActor private final class MainActorWatch {
    private var longest = Duration.zero
    private var done = false

    static func longestBlock(during work: () async throws -> Void) async throws -> Duration {
        let watch = MainActorWatch()
        let clock = ContinuousClock()
        let looking = Task { @MainActor in
            var last = clock.now
            while !watch.done {
                await Task.yield()
                let now = clock.now
                watch.longest = max(watch.longest, last.duration(to: now))
                last = now
            }
        }
        do { try await work() } catch {
            watch.done = true
            throw error
        }
        watch.done = true
        await looking.value
        return watch.longest
    }
}

/// Heavy situations from the performance plan (THE-13). Only with MARGIN_BENCH=1 (`scripts/bench.sh`).
@Suite(.serialized, .enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"))
@MainActor
struct ScenarioBenchmarks {
    /// Drawing on a page with 12 photos: what each pen-up costs on the main thread, and drawing its tile again.
    @Test func benchmarkDrawingOnAPageWithTwelvePhotos() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try freshStore(root)
        let doc = try store.newNotebook("Photos").doc
        let page = doc.notebook.pages[0]
        let cell = CGSize(width: page.size.width / 3, height: page.size.height / 4)
        var photos: [String: CGImage] = [:]
        var elements: [CanvasElement] = []
        for i in 0..<12 {
            photos["photo\(i)"] = try busyImage(1600, 1200, seed: i)   // the size the app decodes photos to
            let frame = CGRect(x: CGFloat(i % 3) * cell.width, y: CGFloat(i / 3) * cell.height, width: cell.width, height: cell.height)
            elements.append(.image(ImageElement(frame: frame.insetBy(dx: 6, dy: 6), assetID: "photo\(i)")))
        }
        try doc.apply(.add(elements), to: page.id)

        let clock = ContinuousClock()
        var display = PageDisplay<CGImage>()
        func show() throws -> (drawing: PageDrawing, missing: Int) {
            let revision = doc.pageRevision(for: page.id)
            let snapshot = PageSnapshot(content: try doc.content(for: page.id), revision: revision, hint: doc.lastDirtyRect(for: page.id))
            let missing = display.show(snapshot) { photos[$0] }.count
            return (PageDrawing(page: page, snapshot: snapshot, hiddenElementIDs: []), missing)
        }
        var shown = try show().drawing
        var penUp: [Double] = [], redraw: [Double] = []
        for case .stroke(let stroke) in benchPageElements(seed: 1, strokes: 40) {
            var next = shown, missing = 0
            var area: CGRect?
            penUp.append(ms(try clock.measure {
                try doc.apply(.add([.stroke(stroke)]), to: page.id)
                (next, missing) = try show()
                area = next.redrawArea(after: shown)
            }))
            #expect(missing == 0)
            let dirty = try #require(area)
            #expect(dirty.width < page.size.width / 2)   // the stroke, not the page
            shown = next
            let tile = CGRect(x: (dirty.minX / 256).rounded(.down) * 256, y: (dirty.minY / 256).rounded(.down) * 256, width: 256, height: 256)
            redraw.append(ms(try clock.measure { try drawTile(tile, page: page, content: next.snapshot.content, images: display.images) }))
        }
        print(String(format: "[bench] drawing on a page with 12 photos: pen-up p50 %.2f ms, its tile p50 %.1f ms, slowest tile %.1f ms",
                     median(penUp), median(redraw), redraw.max() ?? 0))
    }

    /// One eraser drag (500 samples, one per event as the canvas sends them) and one lasso on a page of 5,000 strokes: the
    /// parts that run on the main thread.
    @Test func benchmarkErasingAndLassoOnFiveThousandStrokes() {
        let elements: [CanvasElement] = (0..<5000).map { i in
            let x = Float(20 + (i % 20) * 26), y = Float(20 + (i / 20 % 25) * 31)
            let points = (0..<40).map { j in
                StrokePoint(x: x + Float(j) * 0.6, y: y + 6 * sin(Float(j) * 0.16 + Float(i % 7)), pressure: 0.5, timeOffset: Float(j) / 200)
            }
            let tool: InkTool = i % 10 == 9 ? .highlighter : .pen
            return .stroke(Stroke(tool: tool, color: .black, width: tool == .pen ? 2.5 : 14, points: points))
        }
        // Eight rows across the page, 9 pt per sample.
        let drag: [CGPoint] = (0..<500).map { i in
            let along = CGFloat(i % 62) * 9, row = i / 62
            return CGPoint(x: row.isMultiple(of: 2) ? 20 + along : 578 - along, y: CGFloat(60 + row * 90))
        }
        let clock = ContinuousClock()
        for pixel in [false, true] {
            var session: PageEditing.EraserSession!
            let begin = clock.measure { session = PageEditing.EraserSession(elements: elements, radius: 12, pixelEraser: pixel) }
            let events = drag.map { point in
                clock.measure { if !session.advance(with: [point]).isNull { _ = session.previewElements() } }
            }
            let penUp = clock.measure {
                _ = PageEditing.EraserSession.finished(session, points: drag, elements: elements, radius: 12, pixelEraser: pixel,
                                                       eraseHighlighterOnly: false).commitResult()
            }
            print(String(format: "[bench] %@ eraser, 500 samples on 5,000 strokes: begin %.2f ms, drag %.1f ms (slowest sample %.2f ms), pen-up %.2f ms",
                         pixel ? "pixel" : "stroke", ms(begin), ms(events.reduce(.zero, +)), ms(events.max()!), ms(penUp)))
        }
        let loop: [CGPoint] = (0..<500).map { i in
            let angle = CGFloat(i) / 500 * .pi * 2
            return CGPoint(x: 297 + 250 * cos(angle), y: 420 + 350 * sin(angle))
        }
        var chosen: [UUID] = []
        let lasso = clock.measure { chosen = PageEditing.elementIDs(insideLasso: loop, in: elements) }
        print(String(format: "[bench] lasso of 500 points on 5,000 strokes: %.2f ms, %d chosen", ms(lasso), chosen.count))
    }

    /// One tile crossed by 200 text boxes, first with nothing laid out yet and then again.
    @Test func benchmarkTwoHundredTextBoxesInOneTile() throws {
        let page = PageInfo(size: .a4)
        let boxes: [CanvasElement] = (0..<200).map { (i: Int) -> CanvasElement in
            let frame = CGRect(x: CGFloat(i % 4) * 62, y: CGFloat(i / 4) * 4.8, width: 60, height: 14)
            return .text(TextElement(frame: frame, text: "Note \(i)", fontSize: 10))
        }
        let content = PageContent(pageID: page.id, elements: boxes)
        let tile = CGRect(x: 0, y: 0, width: 256, height: 256)
        #expect(boxes.allSatisfy { $0.bounds.intersects(tile) })
        PageRenderer.clearCaches()
        let clock = ContinuousClock()
        let first = try clock.measure { try drawTile(tile, page: page, content: content) }
        var again: [Double] = []
        for _ in 0..<20 { again.append(ms(try clock.measure { try drawTile(tile, page: page, content: content) })) }
        print(String(format: "[bench] 200 text boxes in one tile: first %.1f ms, then p50 %.1f ms", ms(first), median(again)))
    }

    /// What a launch does on the main thread before the first screen (`SharedLibrary.load`), with 2,000 notebooks of which
    /// 100 are in the trash: read the library, look for expired trash, make the lists the home screen and search read.
    /// Then the two rare cases: 20 notebooks whose 30 days are over, and an index that has to be rebuilt.
    @Test func benchmarkLaunchWithTwoThousandNotebooks() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try store.load()
        try store.withOneIndexWrite {
            for i in 0..<2000 {
                var notebook = Notebook(title: "Notebook \(i)", coverColor: .black)
                notebook.addPage()
                if i < 100 { notebook.deletedAt = .now }
                let package = Layout.package(root, notebook.id)
                try FileManager.default.createDirectory(at: Layout.pagesDir(package), withIntermediateDirectories: true)
                try Layout.write(notebook, to: Layout.notebookFile(package))
                store.didSave(notebook)
            }
        }
        let clock = ContinuousClock()
        var loads: [Double] = [], purges: [Double] = [], lists: [Double] = []
        for _ in 0..<10 {
            let launched = LibraryStore(rootURL: root)
            loads.append(ms(try clock.measure { try launched.load() }))
            #expect(launched.lastLoadUsedIndex)
            purges.append(ms(try clock.measure { try launched.purgeExpiredTrash() }))
            var count = 0
            lists.append(ms(clock.measure { count = launched.savedNotebooks.count + launched.folders.count }))
            #expect(count == 1900)
        }

        let later = LibraryStore(rootURL: root)
        try later.load()
        for notebook in later.trashedNotebooks.dropFirst(20) { try later.restoreNotebook(notebook.id) }
        let over = Date.now.addingTimeInterval(TimeInterval(86_400 * (TrashRetention.days + 1)))
        let expired = ms(try clock.measure { try later.purgeExpiredTrash(now: over) })
        #expect(later.trashedNotebooks.isEmpty)

        try FileManager.default.removeItem(at: root.appending(path: "index.bin"))
        let rebuilt = LibraryStore(rootURL: root)
        let rebuild = ms(try clock.measure { try rebuilt.load() })
        #expect(!rebuilt.lastLoadUsedIndex && rebuilt.notebooks.count == 1980)
        print(String(format: "[bench] launch with 2,000 notebooks: load p50 %.1f ms (max %.1f), trash check p50 %.1f ms (max %.1f), lists p50 %.1f ms; purging 20 expired %.0f ms; index rebuild %.0f ms",
                     median(loads), loads.max() ?? 0, median(purges), purges.max() ?? 0, median(lists), expired, rebuild))
    }

    /// An autosave landing in a library of 2,000 notebooks: how long it holds up the main thread.
    @Test func benchmarkAutosaveWithTwoThousandNotebooks() async throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try freshStore(root)
        try store.withOneIndexWrite {
            // Written directly: `createNotebook` 2,000 times takes far longer than the measurement.
            for i in 0..<2000 {
                var notebook = Notebook(title: "Notebook \(i)", coverColor: .black)
                notebook.addPage()
                let package = Layout.package(root, notebook.id)
                try FileManager.default.createDirectory(at: Layout.pagesDir(package), withIntermediateDirectories: true)
                try Layout.write(notebook, to: Layout.notebookFile(package))
                store.didSave(notebook)
            }
        }
        #expect(store.notebooks.count == 2000)
        let doc = try store.openNotebook(store.notebooks[0].id)
        let page = doc.notebook.pages[0].id
        try doc.apply(.add(benchPageElements(seed: 0)), to: page)
        try await doc.saveInBackground()

        let clock = ContinuousClock()
        var total: [Double] = [], blocked: [Double] = [], listing: [Double] = []
        for case .stroke(let stroke) in benchPageElements(seed: 2, strokes: 15) {
            try doc.apply(.add([.stroke(stroke)]), to: page)
            let start = clock.now
            let block = try await MainActorWatch.longestBlock { try await doc.saveInBackground() }
            total.append(ms(start.duration(to: clock.now)))
            blocked.append(ms(block))
            // What the library views read again after a save.
            var count = 0
            listing.append(ms(clock.measure { count = store.notebooks.count }))
            #expect(count == 2000)
        }
        print(String(format: "[bench] autosave with 2,000 notebooks: main thread held p50 %.2f ms, at most %.2f ms; whole save p50 %.1f ms; library list p50 %.2f ms",
                     median(blocked), blocked.max() ?? 0, median(total), median(listing)))
    }

    /// 500 pages that are pictures, as a scanner makes them: import, the first page's tiles, a fling through 10 pages, first previews.
    @Test func benchmarkScannedFiveHundredPagePDF() throws {
        let root = testTempURL("MarginBench")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Eight different scans (A4 at 150 dpi). Every page gets its own JPEG picture of one.
        var scans: [CGImageSource] = []
        for i in 0..<8 {
            let url = root.appending(path: "scan\(i).jpg")
            let file = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(file, try busyImage(1240, 1754, seed: i), nil)
            #expect(CGImageDestinationFinalize(file))
            scans.append(try #require(CGImageSourceCreateWithURL(url as CFURL, nil)))
        }
        let sheet = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = makePDF(Array(repeating: Spec(media: sheet), count: 500)) { ctx, i in
            if let scan = CGImageSourceCreateImageAtIndex(scans[i % scans.count], 0, nil) { ctx.draw(scan, in: sheet) }
        }
        let store = try freshStore(root)
        let clock = ContinuousClock()
        var summary: NotebookSummary?
        let importTime = try clock.measure { summary = try store.importPDF(data: data, title: "Scan") }
        let doc = try store.openNotebook(try #require(summary).id)
        let refs = doc.notebook.pages.compactMap(\.pdfBacking)
        #expect(refs.count == 500)
        let url = doc.assetURL(refs[0].assetID)

        let renderer = PDFPageRenderer()
        let tiles = PDFPageRenderer.tileRects(pageSize: doc.notebook.pages[0].size, scale: 2)
        let first = try clock.measure { _ = try renderer.renderTile(refs[0], assetURL: url, rect: tiles[0], scale: 2) }
        let before = memoryMB().footprint
        var pages: [Double] = []
        for i in stride(from: 40, to: 500, by: 46) {
            pages.append(ms(try clock.measure {
                for rect in tiles { _ = try renderer.renderTile(refs[i], assetURL: url, rect: rect, scale: 2) }
            }))
        }
        let grown = memoryMB().footprint - before
        let previews = try clock.measure {
            for ref in refs.prefix(12) { _ = try renderer.preview(ref, assetURL: url, maxPixelSize: 256) }
        }
        print(String(format: "[bench] scanned 500-page PDF, %d MB: import %.0f ms; first tile %.1f ms; a whole page (%d tiles) p50 %.0f ms; footprint after %d pages +%.0f MB; first 12 previews %.0f ms",
                     data.count / 1_048_576, ms(importTime), ms(first), tiles.count, median(pages), pages.count, grown, ms(previews)))
    }
}
