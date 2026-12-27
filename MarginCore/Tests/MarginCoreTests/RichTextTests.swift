import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

private let styled = TextElement(frame: CGRect(x: 10, y: 20, width: 200, height: 60), text: "Bold and blue",
                                 runs: [TextRun(start: 0, length: 4, bold: true, underline: true),
                                        TextRun(start: 9, length: 4, font: "Georgia", fontSize: 24, color: .inkBlue, highlight: .highlighterYellow, align: .center)])

@Test func plainTextKeepsItsBytesAndRichTextRoundTrips() throws {
    let plain = TextElement(frame: styled.frame, text: styled.text)
    #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("runs"))
    #expect(try ElementBlob.decode(ElementBlob.encode(.text(styled))) == .text(styled))
    var filled = styled
    filled.fillColor = .highlighterYellow
    #expect(try ElementBlob.decode(ElementBlob.encode(.text(filled))) == .text(filled))
    #expect(ElementBlob.ref(.text(plain)) != ElementBlob.ref(.text(styled)))
    #expect(!ElementBlob.sameBits(.text(plain), .text(styled)))
    #expect(try JSONDecoder().decode(TextElement.self, from: JSONEncoder().encode(styled)) == styled)
    #expect(styled.copy().runs == styled.runs)
}

@Test func badRunsAreClampedNotCrashing() throws {
    let json = #"{"id":"00000000-0000-4000-8000-000000000001","frame":[[0,0],[100,20]],"text":"héllo","fontSize":17,"color":{"r":0,"g":0,"b":0,"a":255},"#
        + #""runs":[{"start":3,"length":99,"bold":true},{"start":-5,"length":2,"italic":true},{"start":0,"length":2,"align":"left"},{"start":1,"length":1,"align":"sideways","bold":true}]}"#
    let t = try JSONDecoder().decode(TextElement.self, from: Data(json.utf8))
    for r in t.runs { #expect(r.start >= 0 && r.start + r.length <= t.text.utf16.count && !r.isPlain) }
    #expect(t.runs.map(\.start) == [1, 3] && t.runs.last?.length == 2)
}

@Test func runsSyncWithTheirText() throws {
    let stamp = Stamp(millis: 1, counter: 0, replica: 1), newer = Stamp(millis: 2, counter: 0, replica: 2)
    let key = RecordKey.inkChunk(UUID(), page: UUID(), chunk: "c")
    let state = ElementState(element: .text(styled), meta: ElementMeta(z: OrderKey("a0"), stamp: stamp, chunk: "c"))
    let record = try RecordCodec.encode(.inkChunk(pageID: key.chunkParts!.page, [state]), key: key)
    #expect(try RecordCodec.decode(record) == .inkChunk(pageID: key.chunkParts!.page, [state]))

    // Styling the words and moving the box on another device merge.
    let plain = TextElement(id: styled.id, frame: styled.frame, text: styled.text)
    var a = ElementState(element: .text(plain), meta: state.meta), b = a
    a.element = .text(styled); a.meta.ts = newer
    var moved = plain; moved.frame.origin.x = 99
    b.element = .text(moved); b.meta.gs = newer
    let joined = a.joined(b)
    #expect(joined == b.joined(a))
    guard case .text(let result) = joined.element else { Issue.record("Expected text"); return }
    #expect(result.runs == styled.runs && result.frame.minX == 99)
}

@Test func scalingScalesRunSizesAndRendererFitsHeight() {
    guard case .text(let scaled) = PageEditing.scale([.text(styled)], by: 2, around: .zero).first else {
        Issue.record("Expected text"); return
    }
    #expect(scaled.runs[1].fontSize == 48)
    let small = PageRenderer.fittingHeight(TextElement(frame: CGRect(x: 0, y: 0, width: 200, height: 10), text: "One"))
    let big = PageRenderer.fittingHeight(TextElement(frame: CGRect(x: 0, y: 0, width: 200, height: 10), text: "One", runs: [TextRun(start: 0, length: 3, fontSize: 40)]))
    #expect(small > 15 && big > small * 2)
    #expect(PageRenderer.fittingHeight(TextElement(frame: CGRect(x: 0, y: 0, width: 200, height: 10), text: "A\n")) > small * 1.5)
    #expect(PageRenderer.textFont(17, family: "No Such Font Family") != nil)
}

@Test @MainActor func unchangedCommitIsNoEditAndRichTextSurvivesReopenAndExport() async throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Rich")
    let id = doc.notebook.id
    try doc.commitTextDraft(styled, on: page, original: nil)
    try doc.commitTextDraft(styled, on: page, original: styled)
    _ = try doc.undo()
    #expect(try doc.content(for: page).elements.isEmpty)
    _ = try doc.redo()
    // Words restyled elsewhere while this box was open unedited: closing it keeps the styling.
    let plain = TextElement(id: styled.id, frame: styled.frame, text: styled.text, fontSize: styled.fontSize, color: styled.color)
    try doc.commitTextDraft(plain, on: page, original: plain)
    #expect(try doc.content(for: page).elements == [.text(styled)])
    try doc.save()
    #expect(try freshStore(root).openNotebook(id).content(for: page).elements == [.text(styled)])
    let bundle = try await NotebookExporter.exportBundle(store.exportSource(id), into: root)
    let imported = try await store.importBundle(at: bundle).notebook
    let copy = try store.openNotebook(imported.id)
    let copied = try copy.content(for: copy.notebook.pages[0].id).elements
    #expect(copied.contains { if case .text(let t) = $0 { return t.runs == styled.runs && t.text == styled.text }; return false })
}
