#if DEBUG
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MarginCore
import UniformTypeIdentifiers

/// Content for the recording runs (MarginUITests/CaptureJourneys.swift). `-MarginCapturePage ruled|dense|photo|pdf|pens`
/// puts that page in front of the demo notebook, `deep` twelve of them with writing, `cards` one each in notebooks of
/// their own (upright and landscape, for the Home cards); `-MarginManyNotebooks <n>` fills the library.
@MainActor enum CaptureFixture {
    static func seed(library: LibraryStore, document: NotebookDocument) throws {
        try manyNotebooks(TestHooks.current.manyNotebooks, library)
        guard let kind = TestHooks.current.capturePage else { return }
        if kind == "cards" {
            for (title, kind) in [("Photosynthesis", "pdf"), ("Lecture 4", "dense"), ("Field trip to the botanical garden", "photo"), ("Slides", "slide")] {
                let notebook = try library.openNotebook(library.createNotebook(title: title, paper: .lined, coverColor: .inkBlue).id)
                try addPage(kind, to: notebook)
                try notebook.save()
            }
            return
        }
        if kind == "deep" { for _ in 0..<11 { try addPage("dense", to: document) } }
        try addPage(kind, to: document)
        try document.save()
    }

    private static func addPage(_ kind: String, to document: NotebookDocument) throws {
        let page: PageInfo
        var elements: [CanvasElement] = []
        switch kind {
        case "pdf": page = try document.insertPDFPages(data: textPDF(), at: 0)[0]
        case "slide": page = try document.insertPDFPages(data: textPDF(CGSize(width: 960, height: 540), fontSize: 20), at: 0)[0]
        case "photo":
            page = try document.addPage(at: 0, paper: .blank)
            let asset = try document.addAsset(photo(), kind: .image)
            elements = [.image(ImageElement(frame: CGRect(x: 47, y: 200, width: 500, height: 375), assetID: asset.id))]
        case "dense", "deep":
            page = try document.addPage(at: 0, paper: .lined)
            elements = (0..<24).flatMap { row in (0..<9).flatMap { word(x: 60 + Float($0) * 54, y: 96 + Float(row) * 30, seed: row * 9 + $0) } }
        case "pens":
            page = try document.addPage(at: 0, paper: .blank)
            elements = pens()
        default: page = try document.addPage(at: 0, paper: .lined)
        }
        // A red and a blue dot, 30 pt apart about the page's centre: a review script finds them in a frame and knows the
        // page's exact place and scale.
        for (dx, color) in [(-15.0, ColorRGBA(r: 255, g: 0, b: 0)), (15.0, ColorRGBA(r: 0, g: 0, b: 255))] {
            elements.append(.stroke(Stroke(tool: .pen, color: color, width: 5, points: [StrokePoint(x: Float(page.size.width / 2 + dx), y: Float(page.size.height / 2))], penStyle: .ball)))
        }
        try document.apply(.add(elements), to: page.id)
    }

    /// Two joined-up strokes that look like a written word: loops of changing height, lighter on the way up.
    private static func word(x: Float, y: Float, seed: Int) -> [CanvasElement] {
        (0..<2).map { part in
            let loops = 2 + (seed + part) % 2, count = loops * 14
            let points = (0...count).map { i -> StrokePoint in
                let t = Float(i) / Float(count), a = t * Float(loops) * 2 * .pi
                let height = 5 + 3 * sin(Float(seed) * 1.7 + t * 5)
                return StrokePoint(x: x + Float(part) * 22 + t * 19 + 2.4 * sin(a), y: y - height * (1 - cos(a)) / 2 * 1.6,
                                   pressure: 0.55 + 0.35 * sin(a), timeOffset: Float(i) * 0.008)
            }
            return .stroke(Stroke(tool: .pen, color: seed % 11 == 0 ? .inkBlue : .black, width: 1.6, points: points))
        }
    }

    /// Every pen at a thin and a thick width, written slowly (points close together) and fast (points far apart).
    private static func pens() -> [CanvasElement] {
        let tools: [(InkTool, PenStyle)] = [(.pen, .fountain), (.pen, .ball), (.pen, .brush), (.pencil, .fountain), (.highlighter, .fountain)]
        return tools.enumerated().flatMap { row, tool in
            [Float(1), 6].enumerated().flatMap { column, width in
                [160, 18].enumerated().map { speed, count -> CanvasElement in
                    let x = 50 + Float(column) * 255, y = 100 + Float(row) * 145 + Float(speed) * 60
                    let points = (0...count).map { i -> StrokePoint in
                        let t = Float(i) / Float(count), a = t * 6 * .pi
                        return StrokePoint(x: x + t * 210 + 14 * sin(a), y: y - 18 * (1 - cos(a)), pressure: 0.6 + 0.4 * sin(a * 0.7), timeOffset: t)
                    }
                    return .stroke(Stroke(tool: tool.0, color: tool.0 == .highlighter ? .highlighterYellow : .black,
                                          width: tool.0 == .highlighter ? width * 3 : width, points: points, penStyle: tool.1))
                }
            }
        }
    }

    /// One page of small print and thin lines, which show blur at once.
    private static func textPDF(_ size: CGSize = CGSize(width: 595, height: 842), fontSize: CGFloat = 10) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let line = fontSize * 1.4
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Times New Roman" as CFString, fontSize, nil)
        for row in 0..<Int((size.height - 114) / line) {
            let text = "\(row + 1). The leaf traps light in the chloroplast and stores it as sugar; water rises through the xylem."
            context.textPosition = CGPoint(x: 60, y: size.height - 62 - CGFloat(row) * line)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), context)
        }
        context.setLineWidth(0.25)
        for i in 0..<30 { context.move(to: CGPoint(x: 480, y: 80 + i * 20)); context.addLine(to: CGPoint(x: 560, y: 90 + i * 22)) }
        context.strokePath()
        context.endPDFPage(); context.closePDF()
        return data as Data
    }

    /// 2400 x 1800 px: colour gradients with a fine grid over them.
    private static func photo() throws -> Data {
        guard let context = CGContext(data: nil, width: 2400, height: 1800, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        for x in 0..<60 { for y in 0..<45 {
            context.setFillColor(CGColor(red: CGFloat(x) / 60, green: CGFloat(y) / 45, blue: CGFloat((x * y) % 45) / 45, alpha: 1))
            context.fill(CGRect(x: x * 40, y: y * 40, width: 39, height: 39))
        } }
        let bytes = NSMutableData()
        guard let image = context.makeImage(), let output = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        return bytes as Data
    }

    private static func manyNotebooks(_ count: Int, _ library: LibraryStore) throws {
        guard count > 0 else { return }
        let folders = try ["Biology", "Chemistry", "History", "Mathematics", "Work"].map { try library.createFolder(name: $0).id }
        let tags = try ["Exam", "To do", "Reading"].map { try library.createTag(name: $0).id }
        let topics = ["Lecture", "Homework", "Summary of the reading for the seminar on Thursday", "Lab report", "Meeting notes", "Ideas"]
        for i in 0..<count {
            let summary = try library.createNotebook(title: "\(topics[i % topics.count]) \(i + 1)", paper: .lined,
                                                     coverColor: ColorRGBA.penPalette[i % ColorRGBA.penPalette.count], folderID: i % 3 == 0 ? nil : folders[i % folders.count],
                                                     createdAt: .now.addingTimeInterval(-86_400 * Double((count - 1 - i) / 10)))   // ten a day, for Home's dates
            if i % 4 == 0 { try library.setTags(summary.id, [tags[i % tags.count]]) }
        }
    }
}
#endif
