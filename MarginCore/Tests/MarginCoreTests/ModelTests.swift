import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
}

private let samplePoints = [
    StrokePoint(x: 10, y: 20, pressure: 0.5, altitude: 1.2, azimuth: 0.3, timeOffset: 0),
    StrokePoint(x: 30, y: 5, pressure: 0.9, altitude: 1.1, azimuth: 0.4, timeOffset: 0.016),
]

@Test func everyModelRoundTripsThroughJSON() throws {
    var notebook = Notebook(title: "Lecture 1")
    notebook.addPage()
    notebook.insertPage(PageInfo(pdfBacking: PDFPageRef(assetID: "abc", pageIndex: 3)))
    notebook.folderIDs = [UUID()]
    notebook.tagIDs = [UUID()]
    #expect(try roundTrip(notebook) == notebook)

    let content = PageContent(pageID: notebook.pages[0].id, elements: [
        .stroke(Stroke(tool: .pen, color: .black, width: 2, points: samplePoints)),
        .text(TextElement(frame: CGRect(x: 1, y: 2, width: 3, height: 4), text: "hi")),
        .image(ImageElement(frame: .zero, assetID: "abc")),
    ])
    #expect(try roundTrip(content) == content)
    let folder = Folder(name: "School", parentID: UUID())
    #expect(try roundTrip(folder) == folder)
    let tag = Tag(name: "math", color: .highlighterYellow)
    #expect(try roundTrip(tag) == tag)
    let asset = AssetRef(data: Data("pdf".utf8), kind: .pdf)
    #expect(try roundTrip(asset) == asset)
}

@Test func canvasElementUsesReadableTypeKey() throws {
    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
        CanvasElement.text(TextElement(frame: .zero, text: "a"))
    )) as? [String: Any]
    #expect(json?["type"] as? String == "text")
    #expect(json?["text"] as? String == "a")
}

@Test func pointCodecRoundTripsAndIsCompact() throws {
    let data = StrokePointCodec.encode(samplePoints)
    #expect(data.count == 1 + samplePoints.count * 24)
    #expect(try StrokePointCodec.decode(data) == samplePoints)
    #expect(try StrokePointCodec.decode(StrokePointCodec.encode([])) == [])
}

/// Pins the on-disk format: values with exact binary forms, little-endian Float32, in field order.
@Test func pointCodecBytesArePinned() throws {
    let point = StrokePoint(x: 1.5, y: -2, pressure: 0.25, altitude: 1, azimuth: 0.5, timeOffset: 0.125)
    let bytes: [UInt8] = [1,
                          0x00, 0x00, 0xC0, 0x3F,  // 1.5
                          0x00, 0x00, 0x00, 0xC0,  // -2
                          0x00, 0x00, 0x80, 0x3E,  // 0.25
                          0x00, 0x00, 0x80, 0x3F,  // 1
                          0x00, 0x00, 0x00, 0x3F,  // 0.5
                          0x00, 0x00, 0x00, 0x3E]  // 0.125
    #expect([UInt8](StrokePointCodec.encode([point])) == bytes)
    #expect(try StrokePointCodec.decode(Data(bytes)) == [point])
    // A slice (non-zero startIndex) decodes the same.
    #expect(try StrokePointCodec.decode((Data([9]) + Data(bytes)).dropFirst()) == [point])
}

@Test func pointCodecRejectsBadData() {
    #expect(throws: StrokePointCodec.DecodingError.empty) { try StrokePointCodec.decode(Data()) }
    #expect(throws: StrokePointCodec.DecodingError.unsupportedVersion(9)) { try StrokePointCodec.decode(Data([9])) }
    #expect(throws: StrokePointCodec.DecodingError.truncated) {
        try StrokePointCodec.decode(StrokePointCodec.encode(samplePoints).dropLast())
    }
}

@Test func strokeBoundsIncludeHalfWidthAndTrackEdits() {
    var stroke = Stroke(tool: .pen, color: .black, width: 4, points: samplePoints)
    #expect(stroke.bounds == CGRect(x: 8, y: 3, width: 24, height: 19))
    stroke.points.append(StrokePoint(x: 100, y: 100))
    #expect(stroke.bounds.maxX == 102)
    #expect(Stroke(tool: .pen, color: .black, width: 1, points: []).bounds.isNull)
}

@Test func pageOrderingOperations() {
    var nb = Notebook(title: "n")
    let a = nb.addPage(), b = nb.addPage(), c = nb.addPage(at: 0)
    #expect(nb.pages.map(\.id) == [c.id, a.id, b.id])
    nb.movePage(from: 0, to: 2)
    #expect(nb.pages.map(\.id) == [a.id, b.id, c.id])
    nb.movePage(from: 99, to: 0) // out of range: no-op
    nb.addPage(at: 99)            // clamps to end
    #expect(nb.pages.count == 4)
    #expect(nb.removePage(id: b.id)?.id == b.id)
    #expect(nb.removePage(id: b.id) == nil)
    #expect(nb.pages.map(\.id).prefix(2) == [a.id, c.id])
}

@Test func newPagesUseNotebookDefaults() {
    var nb = Notebook(title: "n", defaultPageSize: .letter, defaultPaper: .lined)
    let page = nb.addPage()
    #expect(page.size == .letter && page.paper == .lined)
}

@Test func folderCycleDetection() {
    let root = Folder(name: "root")
    let child = Folder(name: "child", parentID: root.id)
    let grandchild = Folder(name: "gc", parentID: child.id)
    let all = Dictionary(uniqueKeysWithValues: [root, child, grandchild].map { ($0.id, $0) })

    #expect(Folder.wouldCreateCycle(moving: root.id, into: grandchild.id, folders: all))
    #expect(Folder.wouldCreateCycle(moving: root.id, into: root.id, folders: all))
    #expect(!Folder.wouldCreateCycle(moving: grandchild.id, into: root.id, folders: all))
    #expect(!Folder.wouldCreateCycle(moving: child.id, into: nil, folders: all))
}

@Test func tagNamesAreUniqueIgnoringCaseAndAccents() {
    let math = Tag(name: "Math")
    let tags = [math, Tag(name: "Café")]
    #expect(Tag.isNameTaken(" math ", in: tags))
    #expect(Tag.isNameTaken("cafe", in: tags))
    #expect(!Tag.isNameTaken("Physics", in: tags))
    #expect(!Tag.isNameTaken("MATH", in: tags, excluding: math.id)) // renaming itself
}

@Test func sameBytesGiveSameAssetID() {
    #expect(AssetRef(data: Data("x".utf8), kind: .pdf).id == AssetRef(data: Data("x".utf8), kind: .image).id)
    #expect(AssetRef(data: Data("x".utf8), kind: .pdf).id != AssetRef(data: Data("y".utf8), kind: .pdf).id)
}
