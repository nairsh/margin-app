import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

@Test func stickyFillRoundTripsAndChangesHistoryRefs() throws {
    let plain = TextElement(frame: CGRect(x: 5, y: 10, width: 180, height: 180), text: "Note")
    let old = try JSONEncoder().encode(plain)
    #expect(try JSONDecoder().decode(TextElement.self, from: old).fillColor == nil)
    var sticky = plain
    sticky.fillColor = .highlighterYellow
    #expect(try ElementBlob.decode(ElementBlob.encode(.text(sticky))) == .text(sticky))
    #expect(ElementBlob.ref(.text(plain)) != ElementBlob.ref(.text(sticky)))
    #expect(!ElementBlob.sameBits(.text(plain), .text(sticky)))
    let stamp = Stamp(millis: 1, counter: 0, replica: 1)
    let key = RecordKey.inkChunk(UUID(), page: UUID(), chunk: "c")
    let state = ElementState(element: .text(sticky), meta: ElementMeta(z: OrderKey("a0"), stamp: stamp, chunk: "c"))
    let record = try RecordCodec.encode(.inkChunk(pageID: key.chunkParts!.page, [state]), key: key)
    #expect(try RecordCodec.decode(record) == .inkChunk(pageID: key.chunkParts!.page, [state]))
}

@Test func stickyStyleMergesWithConcurrentWordsAndMove() {
    let text = TextElement(frame: CGRect(x: 0, y: 0, width: 180, height: 180), text: "Before")
    let stamp = Stamp(millis: 1, counter: 0, replica: 1)
    let newer = Stamp(millis: 2, counter: 0, replica: 2)
    let meta = ElementMeta(z: OrderKey("a0"), stamp: stamp, chunk: "c")
    var a = ElementState(element: .text(text), meta: meta)
    var b = a
    var paper = text; paper.fillColor = .highlighterYellow
    a.element = .text(paper); a.meta.ss = newer
    var words = text; words.text = "After"; words.frame.origin.x = 50
    b.element = .text(words); b.meta.ts = newer; b.meta.gs = newer
    let joined = a.joined(b)
    #expect(joined == b.joined(a))
    guard case .text(let result) = joined.element else { Issue.record("Expected text"); return }
    #expect(result.fillColor == paper.fillColor && result.text == "After" && result.frame.minX == 50)
}

@Test @MainActor func toolsSurviveUndoReopenAndBundleExport() async throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Tools")
    let id = doc.notebook.id
    var elements = DrawnShape.allCases.map { CanvasElement.stroke($0.stroke(from: CGPoint(x: 30, y: 40), to: CGPoint(x: 200, y: 230), color: .inkBlue, width: 3)) }
    for element in elements {
        guard case .stroke(let s) = element else { continue }
        #expect(!s.points.isEmpty)
        #expect(!PageEditing.strokeIDs(hitBy: [CGPoint(x: Double(s.points[0].x), y: Double(s.points[0].y))], radius: 4, in: [element]).isEmpty)
    }
    elements.append(.stroke(Stroke(tool: .pencil, color: .black, width: 4, points: [StrokePoint(x: 20, y: 20), StrokePoint(x: 80, y: 80)])))
    let sticky = TextElement(frame: CGRect(x: 50, y: 60, width: 180, height: 180), text: "Remember", fillColor: .highlighterYellow)
    elements.append(.text(sticky))
    try doc.apply(.add(elements), to: page)
    _ = try doc.undo()
    #expect(try doc.content(for: page).elements.isEmpty)
    _ = try doc.redo()
    try doc.save()
    let reopened = try freshStore(root).openNotebook(id)
    #expect(try reopened.content(for: page).elements == elements)
    let bundle = try await NotebookExporter.exportBundle(store.exportSource(id), into: root)
    let imported = try await store.importBundle(at: bundle).notebook
    let copy = try store.openNotebook(imported.id)
    let copied = try copy.content(for: copy.notebook.pages[0].id).elements
    #expect(copied.count == elements.count)
    #expect(copied.contains { if case .text(let t) = $0 { return t.fillColor == sticky.fillColor && t.text == sticky.text }; return false })
}

@Test @MainActor func moveToPageGivesNewIDsAndUndoesAsOneStep() throws {
    let store = try freshStore()
    let (doc, source) = try store.newNotebook("Move")
    let id = doc.notebook.id
    let target = try doc.addPage().id
    let ink = CanvasElement.stroke(Stroke(tool: .pen, color: .inkBlue, width: 3, points: [StrokePoint(x: 100, y: 100), StrokePoint(x: 160, y: 120)]))
    let stays = CanvasElement.stroke(Stroke(tool: .pen, color: .black, width: 3, points: [StrokePoint(x: 300, y: 300), StrokePoint(x: 360, y: 320)]))
    try doc.apply(.add([ink, stays]), to: source)
    // A link anchored on the ink goes with it; one anchored elsewhere stays (ADR-019).
    let carried = PageLink(rect: CGRect(x: 100, y: 100, width: 60, height: 20), target: LinkTarget(notebookID: id, pageID: target))
    let left = PageLink(rect: CGRect(x: 300, y: 300, width: 60, height: 20), target: LinkTarget(notebookID: id, pageID: target))
    try doc.setLinks([carried, left], forPage: source)

    let moved = try doc.moveElements([ink.id], from: source, to: target)
    #expect(moved == 1)
    #expect(try doc.content(for: source).elements == [stays])
    // Same ink in the same spot, under a new id (like cut and paste), so sync never sees one id on two pages.
    let landed = try doc.content(for: target).elements
    #expect(landed.count == 1)
    #expect(landed.first?.id != ink.id)
    guard case .stroke(let original) = ink, case .stroke(let placed)? = landed.first else { Issue.record("not a stroke"); return }
    #expect(placed.points == original.points && placed.color == original.color && placed.width == original.width)
    #expect(doc.notebook.pages[0].links == [left])
    #expect(doc.notebook.pages[1].links == [carried])

    // One undo puts the element and the link back, exactly.
    _ = try doc.undo()
    #expect(try doc.content(for: source).elements == [ink, stays])
    #expect(try doc.content(for: target).elements.isEmpty)
    // Links are stored sorted by id (random), so compare without order.
    #expect(Set(doc.notebook.pages[0].links.map(\.id)) == [carried.id, left.id] && doc.notebook.pages[0].links.count == 2)
    #expect(doc.notebook.pages[1].links.isEmpty)
    // And one redo moves them again.
    _ = try doc.redo()
    #expect(try doc.content(for: source).elements == [stays])
    #expect(try doc.content(for: target).elements == landed)

    // Nothing to move, same page or an unknown page: no edit, no undo entry, and a throw for the unknown one.
    let entries = doc.undoStack.count
    #expect(try doc.moveElements([], from: source, to: target) == 0)
    #expect(try doc.moveElements([ink.id], from: target, to: target) == 0)
    #expect(try doc.moveElements([UUID()], from: source, to: target) == 0)
    #expect(throws: StorageError.self) { try doc.moveElements([ink.id], from: target, to: UUID()) }
    #expect(doc.undoStack.count == entries)
}

/// PR #43: a crash between page files during a cross-page move may duplicate the ink, never lose it. Covers an
/// existing target page and a target created in the same save (its file is invisible until notebook.json lists it).
@Test(arguments: [false, true]) @MainActor func crossPageMoveSurvivesACrashAtEveryWriteStep(newTarget: Bool) throws {
    struct Crash: Error {}
    for step in [WriteStep.afterGainingPages, .afterPageFiles, .afterNotebook] {
        let store = try freshStore(), root = store.rootURL
        let (doc, source) = try store.newNotebook("Move crash")
        let id = doc.notebook.id
        let points = [StrokePoint(x: 100, y: 100), StrokePoint(x: 160, y: 120)]
        let ink = CanvasElement.stroke(Stroke(tool: .pen, color: .inkBlue, width: 3, points: points))
        try doc.apply(.add([ink]), to: source)
        var target: UUID? = nil
        if !newTarget { target = try doc.addPage().id }
        try doc.save()
        if newTarget { target = try doc.addPage().id }
        #expect(try doc.moveElements([ink.id], from: source, to: #require(target)) == 1)
        doc.writer.fault = { if $0 == step { throw Crash() } }
        #expect(throws: Crash.self) { try doc.save() }

        let reopened = try freshStore(root).openNotebook(id)
        var copies = 0
        for page in reopened.notebook.pages {
            for case .stroke(let s) in try reopened.content(for: page.id).elements where s.points == points { copies += 1 }
        }
        #expect(copies >= 1, "\(step) newTarget=\(newTarget): the moved ink must survive")
    }
}

@Test @MainActor func stickyHistoryPacksItsFillBeforeRecolourAndErase() async throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Paper history")
    let id = doc.notebook.id
    let original = TextElement(frame: CGRect(x: 10, y: 10, width: 180, height: 180), text: "", fillColor: .highlighterYellow)
    _ = try doc.commitTextDraft(original, on: page, original: nil)
    doc.checkpoint()
    try doc.save()
    let version = try #require(await doc.versions(of: page).first { $0.elementCount == 1 })
    var changed = original; changed.fillColor = .inkBlue
    try doc.apply(.update([.text(changed)]), to: page)
    try doc.save()
    try doc.apply(.remove([original.id]), to: page)
    try doc.save()
    let reopened = try freshStore(root).openNotebook(id)
    let content = try await reopened.content(of: version)
    #expect(content.missing == 0)
    #expect(content.elements == [.text(original)])
}

/// The distinct pixel values in a block of a page thumbnail drawn at 1 pixel per point.
private func distinctPixels(of stroke: Stroke, block: CGRect) throws -> (values: Set<UInt32>, bytes: Data) {
    let page = PageInfo(size: PageSize(width: 200, height: 200), paper: .blank)
    var content = PageContent(pageID: page.id)
    content.elements = [.stroke(stroke)]
    let image = try #require(PageRenderer.thumbnail(page: page, content: content, maxPixelSize: 200))
    let data = try #require(image.dataProvider?.data as Data?)
    var values = Set<UInt32>()
    for y in Int(block.minY)..<Int(block.maxY) {
        for x in Int(block.minX)..<Int(block.maxX) {
            let i = y * image.bytesPerRow + x * 4
            values.insert(UInt32(data[i]) << 24 | UInt32(data[i + 1]) << 16 | UInt32(data[i + 2]) << 8 | UInt32(data[i + 3]))
        }
    }
    return (values, data)
}

@Test func pencilIsGrainyButDeterministicWhilePenIsFlat() throws {
    let points = stride(from: 20.0, through: 180.0, by: 2.0).map { StrokePoint(x: Float($0), y: 100) }
    let block = CGRect(x: 40, y: 96, width: 120, height: 8)
    let pen = try distinctPixels(of: Stroke(tool: .pen, color: .black, width: 30, points: points), block: block)
    let pencil = try distinctPixels(of: Stroke(tool: .pencil, color: .black, width: 30, points: points), block: block)
    #expect(pen.values.count == 1)
    #expect(pencil.values.count > 1)
    let again = try distinctPixels(of: Stroke(tool: .pencil, color: .black, width: 30, points: points), block: block)
    #expect(again.bytes == pencil.bytes)
}

@Test func everyDrawnShapeStaysInsideItsDragAndIsNeverEmpty() {
    let a = CGPoint(x: 30, y: 40), b = CGPoint(x: 230, y: 160), width: Float = 3
    for shape in DrawnShape.allCases {
        let s = shape.stroke(from: a, to: b, color: .inkBlue, width: width)
        #expect(s.tool == .pen && s.color == .inkBlue && s.width == width, "\(shape)")
        #expect(s.points.count >= 2, "\(shape)")
        for p in s.points {
            #expect(p.x >= 30 - 1 && p.x <= 230 + 1 && p.y >= 40 - 1 && p.y <= 160 + 1, "\(shape)")
        }
        #expect(!StrokeGeometry.path(for: s).isEmpty, "\(shape)")
    }
}
