import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// ADR-038: highlights are drawn under all ink and text, and on the photos and sticky notes they were drawn over.
struct HighlighterOrderTests {
    private let page = PageInfo(size: PageSize(width: 200, height: 200))
    private let photo = ImageElement(frame: CGRect(x: 100, y: 0, width: 60, height: 200), assetID: "photo")

    private func line(_ tool: InkTool, _ color: ColorRGBA, from a: (Float, Float), to b: (Float, Float)) -> CanvasElement {
        .stroke(Stroke(tool: tool, color: color, width: 20, points: [StrokePoint(x: a.0, y: a.1), StrokePoint(x: b.0, y: b.1)], penStyle: .ball))
    }
    private var pen: CanvasElement { line(.pen, .inkBlue, from: (50, 20), to: (50, 180)) }
    private var highlight: CanvasElement { line(.highlighter, .highlighterYellow, from: (10, 100), to: (190, 100)) }

    /// RGBA pixels of the page, drawn at once or in tiles of `tile` points.
    private func pixels(_ elements: [CanvasElement], tile: CGFloat = 200, page: PageInfo? = nil) throws -> [UInt8] {
        let page = page ?? self.page
        let green = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        green.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)); green.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let picture = green.makeImage()
        var data = [UInt8](repeating: 0, count: 200 * 200 * 4)
        try data.withUnsafeMutableBytes { bytes in
            let ctx = try #require(CGContext(data: bytes.baseAddress, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 800,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.translateBy(x: 0, y: 200); ctx.scaleBy(x: 1, y: -1)
            for x in stride(from: 0, to: 200, by: tile) {
                for y in stride(from: 0, to: 200, by: tile) {
                    PageRenderer.draw(page: page, content: PageContent(pageID: page.id, elements: elements), in: ctx,
                                      rect: CGRect(x: x, y: y, width: tile, height: tile), image: { _ in picture })
                }
            }
        }
        return data
    }
    private func pixel(_ data: [UInt8], _ x: Int, _ y: Int) -> [UInt8] { Array(data[((y * 200 + x) * 4)..<((y * 200 + x) * 4 + 3)]) }

    @Test func aHighlightDrawnOverInkGoesBehindIt() throws {
        let drawn = try pixels([pen, highlight])
        #expect(pixel(drawn, 50, 100) == pixel(try pixels([pen]), 50, 100), "the ink keeps its colour")
        #expect(pixel(drawn, 80, 100) != [255, 255, 255], "beside the ink the highlight shows")
        #expect(try drawn == pixels([highlight, pen]))
    }

    @Test func itStaysAboveAPhotoOrAStickyNote() throws {
        let note = TextElement(frame: photo.frame, text: "", fillColor: ColorRGBA(r: 0, g: 255, b: 0))
        for cover in [CanvasElement.image(photo), .text(note)] {
            let drawn = try pixels([cover, pen, highlight])
            #expect(pixel(drawn, 130, 100) != pixel(drawn, 130, 20), "highlighted")
            #expect(pixel(drawn, 50, 100) == pixel(drawn, 50, 40), "and still behind ink drawn after the photo")
        }
        // A photo elsewhere on the page changes nothing.
        let away = CanvasElement.image(ImageElement(frame: CGRect(x: 0, y: 150, width: 200, height: 50), assetID: "photo"))
        #expect(pixel(try pixels([pen, away, highlight]), 50, 100) == pixel(try pixels([pen]), 50, 100))
    }

    @Test func aHighlightShowsOnDarkPaper() throws {
        var dark = page
        dark.paper.backgroundColor = ColorRGBA(r: 20, g: 20, b: 24)
        let chalk = line(.pen, .white, from: (50, 20), to: (50, 180)), drawn = try pixels([chalk, highlight], page: dark)
        #expect(pixel(drawn, 90, 100)[0] > pixel(drawn, 90, 40)[0] + 60, "lighter than the paper")
        #expect(pixel(drawn, 50, 100) == [255, 255, 255], "and still behind the ink")
    }

    /// The page keeps black ink black and only shows it light on dark paper, so on white paper it is black again.
    @Test func blackInkCanBeSeenOnEveryPaper() throws {
        let ink = line(.pen, .black, from: (20, 100), to: (180, 100)), words = CanvasElement.text(TextElement(frame: CGRect(x: 10, y: 20, width: 80, height: 40), text: "MMM", fontSize: 30, color: .black))
        let note = CanvasElement.text(TextElement(frame: photo.frame, text: "", fillColor: ColorRGBA(r: 255, g: 230, b: 120)))
        var dark = page
        dark.paper = .blank
        dark.paper.select(.dark)
        func brightest(_ drawn: [UInt8]) -> UInt8 { (20..<60).flatMap { y in (10..<90).map { pixel(drawn, $0, y)[0] } }.max()! }
        let onDark = try pixels([note, ink, words], page: dark), onWhite = try pixels([note, ink, words])
        #expect(pixel(onDark, 50, 100)[0] > 230)
        #expect(brightest(onDark) > 200, "text too")
        #expect(pixel(onWhite, 50, 100) == [0, 0, 0], "another paper: black again")
        #expect(pixel(onDark, 130, 100) == [0, 0, 0], "over a sticky note it stays black")
        #expect(pixel(onDark, 170, 100)[0] > 230, "and is light again beside it")
        #expect(try pixels([note, ink, words], tile: 50, page: dark) == onDark, "the same in tiles")
        // The next stroke has its own colour after the clipped one.
        let blue = line(.pen, .inkBlue, from: (20, 150), to: (90, 150))
        #expect(try pixel(pixels([note, ink, blue], page: dark), 50, 150) == pixel(pixels([blue]), 50, 150))
    }

    /// On screen a PDF page is three layers: the PDF, the highlights blended with it, the ink. Together they look like the
    /// export, which draws all at once. On light pages and dark ones.
    @Test(arguments: [false, true]) func theLayersOfAPDFPageAddUpToTheExport(dark: Bool) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB)), rect = CGRect(x: 0, y: 0, width: 200, height: 200)
        func context() throws -> CGContext {
            let ctx = try #require(CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 800, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.translateBy(x: 0, y: 200); ctx.scaleBy(x: 1, y: -1)
            return ctx
        }
        let (pdf, file) = try pdfPage(dark: dark)
        _ = PageRenderer.thumbnail(page: pdf, content: PageContent(pageID: pdf.id, elements: [highlight]), maxPixelSize: 50, pdf: { _ in file })   // measures it
        #expect(pdf.hasDarkPaper == dark)
        let second = line(.highlighter, .highlighterPink, from: (150, 40), to: (150, 180))
        let content = PageContent(pageID: pdf.id, elements: [pen, highlight, second, .image(photo), line(.highlighter, .highlighterGreen, from: (62, 100), to: (190, 100))])
        func draw(_ part: PageRenderer.Part, in ctx: CGContext, all: Bool = false) {
            PageRenderer.draw(page: pdf, content: content, in: ctx, rect: rect, image: { _ in nil }, pdf: { _ in file }, drawBackground: all, part: part)
        }
        let atOnce = try context(), layered = try context()
        draw(.all, in: atOnce, all: true)
        PageRenderer.draw(page: pdf, content: PageContent(pageID: pdf.id), in: layered, rect: rect, image: { _ in nil }, pdf: { _ in file })
        for (part, blend) in [(PageRenderer.Part.highlights, dark ? CGBlendMode.screen : .multiply), (.ink, .normal)] {
            let layer = try context()
            draw(part, in: layer)
            layered.saveGState()
            layered.translateBy(x: 0, y: 200); layered.scaleBy(x: 1, y: -1)
            layered.setBlendMode(blend)
            layered.draw(try #require(layer.makeImage()), in: rect)
            layered.restoreGState()
        }
        let a = try #require(atOnce.data).assumingMemoryBound(to: UInt8.self), b = try #require(layered.data).assumingMemoryBound(to: UInt8.self)
        #expect((0..<160_000).allSatisfy { abs(Int(a[$0]) - Int(b[$0])) <= 4 })
        // The page's text at x 70...80, under the first highlight and beside the photo under the last one, keeps its colour.
        #expect(abs(Int(b[(100 * 200 + 75) * 4]) - (dark ? 255 : 0)) <= 2)
        #expect(b[(100 * 200 + 75) * 4 + 2] == a[(100 * 200 + 75) * 4 + 2])
    }

    /// A 200 x 200 PDF page: white with black "text", or the reverse.
    private func pdfPage(dark: Bool) throws -> (PageInfo, CGPDFDocument) {
        let data = makePDF([Spec(media: CGRect(x: 0, y: 0, width: 200, height: 200))]) { ctx, _ in
            ctx.setFillColor(CGColor(gray: dark ? 0 : 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            ctx.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: 1)); ctx.fill(CGRect(x: 70, y: 80, width: 10, height: 40))
        }
        var pdf = page
        pdf.pdfBacking = PDFPageRef(assetID: "\(UUID())", pageIndex: 0)
        let provider = try #require(CGDataProvider(data: data as CFData))
        return (pdf, try #require(CGPDFDocument(provider)))
    }

    /// Slides on black: multiplied, the highlight would be gone. The thumbnail (and the export, which draws the same way)
    /// needs no earlier look at the page.
    @Test func aHighlightShowsOnADarkPDFPage() throws {
        let (pdf, file) = try pdfPage(dark: true)
        let image = try #require(PageRenderer.thumbnail(page: pdf, content: PageContent(pageID: pdf.id, elements: [highlight]), maxPixelSize: 200, pdf: { _ in file }))
        var data = [UInt8](repeating: 0, count: 160_000)
        data.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 800, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 200))
        }
        #expect(pixel(data, 120, 100)[0] > 80 && pixel(data, 120, 40)[0] < 5)
    }

    /// Beside a photo a highlight lies on the paper: behind the ink, whatever was drawn first.
    @Test func besideAPhotoAHighlightIsStillBehindTheInk() throws {
        #expect(pixel(try pixels([pen, .image(photo), highlight]), 50, 100) == pixel(try pixels([pen]), 50, 100))
    }

    @Test func everyTileAgrees() throws {
        let elements = [pen, .image(photo), line(.pen, .inkRed, from: (180, 20), to: (180, 180)), highlight]
        #expect(try pixels(elements) == pixels(elements, tile: 40))
    }

    @Test func movingAPhotoChangesOnlyWhatItCovered() throws {
        var moved = photo
        moved.frame.origin.y = 150
        func drawing(_ photo: ImageElement, _ revision: UInt64) -> PageDrawing {
            PageDrawing(page: page, snapshot: PageSnapshot(content: PageContent(pageID: page.id, elements: [pen, .image(photo), highlight]),
                                                           revision: revision, hint: nil), hiddenElementIDs: [])
        }
        let area = try #require(drawing(moved, 2).redrawArea(after: drawing(photo, 1)))
        let before = try pixels([pen, .image(photo), highlight]), after = try pixels([pen, .image(moved), highlight])
        let stale = (0..<40_000).filter { !area.contains(CGPoint(x: $0 % 200, y: $0 / 200)) && pixel(before, $0 % 200, $0 / 200) != pixel(after, $0 % 200, $0 / 200) }
        #expect(stale.isEmpty)
        #expect(pixel(before, 130, 100) != pixel(after, 130, 100))
    }
}
