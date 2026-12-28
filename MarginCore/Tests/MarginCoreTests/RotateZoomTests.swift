import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// "Rotate page" (ADR-028) and sharp tiles at 800 % zoom.

// MARK: Helpers

/// One 200x100 pt page with a red marker near the bottom-left of the PDF (PDF x 10...30, y 10...20, y up), so on the
/// unturned page (y down) it sits at x 10...30, y 80...90.
private func markerPDF() -> Data {
    makePDF([Spec(media: CGRect(x: 0, y: 0, width: 200, height: 100))]) { ctx, _ in
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 10, y: 10, width: 20, height: 10))
    }
}

/// The pixel at (x, y), row 0 at the top, as RGBA8.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    var px = [UInt8](repeating: 0, count: 4)
    px.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) in
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // Shift the image so pixel (x, y) from its top lands on the single output pixel (bitmap contexts are y up).
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    }
    return px
}

private func isRed(_ image: CGImage, _ x: Int, _ y: Int) -> Bool {
    let p = pixel(image, x, y)
    return p[0] > 200 && p[1] < 80 && p[2] < 80
}

private func isWhite(_ image: CGImage, _ x: Int, _ y: Int) -> Bool {
    let p = pixel(image, x, y)
    return p[0] > 240 && p[1] > 240 && p[2] > 240
}

func isDarkPixel(_ image: CGImage, _ x: Int, _ y: Int) -> Bool {
    let p = pixel(image, x, y)
    return p[0] < 100 && p[1] < 100 && p[2] < 100
}

/// Rows from the top of `column` x until the first dark pixel, minus the last white one above it: how many pixels an
/// edge takes to go from white to dark. nil if there is no such edge.
private func edgeWidth(_ image: CGImage, column x: Int) -> Int? {
    var lastWhite = -1
    for y in 0..<image.height {
        if isWhite(image, x, y) { lastWhite = y } else if isDarkPixel(image, x, y) { return lastWhite >= 0 ? y - lastWhite : nil }
    }
    return nil
}

/// The page area `rect` drawn by `PageRenderer` at `scale` pixels per point, the way a CATiledLayer tile asks for it.
private func inkTile(_ page: PageInfo, _ content: PageContent, rect: CGRect, scale: CGFloat) -> CGImage? {
    let pw = Int((rect.width * scale).rounded(.up)), ph = Int((rect.height * scale).rounded(.up))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
    ctx.translateBy(x: 0, y: CGFloat(ph))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.translateBy(x: -rect.minX, y: -rect.minY)
    PageRenderer.draw(page: page, content: content, in: ctx, rect: rect, image: { _ in nil })
    return ctx.makeImage()
}

/// A page with a stroke, a text box, an image and links both ways (all on the 1/1024 pt grid).
@MainActor
private func turnFixture() throws -> (store: LibraryStore, doc: NotebookDocument, page: UUID, other: UUID) {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook("Turn")
    let other = try doc.addPage().id
    let stroke = Stroke(tool: .pen, color: .black, width: 3, points: [
        StrokePoint(x: 40, y: 60.5, pressure: 0.5, azimuth: 0.3, timeOffset: 0),
        StrokePoint(x: 120.25, y: 300, pressure: 0.6, timeOffset: 0.05),
        StrokePoint(x: 300.25, y: 700, pressure: 0.7, timeOffset: 0.1),
    ])
    let text = TextElement(frame: CGRect(x: 72, y: 100, width: 230, height: 40), text: "Turn me")
    let image = ImageElement(frame: CGRect(x: 400, y: 500, width: 120, height: 80), assetID: String(repeating: "a", count: 64))
    try doc.apply(.add([.stroke(stroke), .text(text), .image(image)]), to: page)
    try doc.setLinks([PageLink(rect: CGRect(x: 50, y: 50, width: 100, height: 20), target: LinkTarget(notebookID: doc.notebook.id, pageID: other))],
                     forPage: page)
    try doc.setLinks([PageLink(rect: CGRect(x: 10, y: 10, width: 40, height: 20),
                               target: LinkTarget(notebookID: doc.notebook.id, pageID: page, rect: CGRect(x: 40, y: 60, width: 200, height: 50)))],
                     forPage: other)
    return (store, doc, page, other)
}

// MARK: Geometry

@Test @MainActor func fourQuarterTurnsGiveBackIdenticalContent() throws {
    let (_, doc, page, other) = try turnFixture()
    let before = try doc.content(for: page).elements
    let info = doc.notebook.pages[0]
    let links = doc.notebook.pages.map(\.links)

    try doc.rotatePages([page], clockwise: true)
    let turned = doc.notebook.pages[0]
    #expect(turned.size == PageSize(width: info.size.height, height: info.size.width))
    // Clockwise: (x, y) goes to (height - y, x). The first point (40, 60.5) on A4 lands near (781.39, 40).
    guard case .stroke(let s) = try doc.content(for: page).elements[0] else { Issue.record("not a stroke"); return }
    #expect(abs(Double(s.points[0].x) - (info.size.height - 60.5)) < 0.001 && s.points[0].y == 40)
    #expect(s.points[0].pressure == 0.5 && s.points[0].azimuth == 0.3 && s.points[0].timeOffset == 0)
    // The text box keeps its size and stays upright; its centre turns.
    guard case .text(let t) = try doc.content(for: page).elements[1] else { Issue.record("not text"); return }
    #expect(t.frame.size == CGSize(width: 230, height: 40))
    #expect(abs(t.frame.midX - (info.size.height - 120)) < 0.001 && abs(t.frame.midY - 187) < 0.001)
    // The anchor turns with the page; the link on the other page follows its target spot.
    #expect(turned.links[0].rect.size == CGSize(width: 20, height: 100))
    #expect(doc.notebook.pages[1].links[0].target.rect?.size == CGSize(width: 50, height: 200))
    #expect(doc.notebook.pages[1].links[0].rect == links[1][0].rect)

    for _ in 0..<3 { try doc.rotatePages([page], clockwise: true) }
    #expect(try doc.content(for: page).elements == before)
    #expect(doc.notebook.pages[0].size == info.size)
    #expect(doc.notebook.pages.map(\.links) == links)

    // A turn and its opposite, and the other page alone, too.
    try doc.rotatePages([page], clockwise: false)
    try doc.rotatePages([page], clockwise: true)
    try doc.rotatePages([other, other], clockwise: false)
    try doc.rotatePages([other], clockwise: true)
    #expect(try doc.content(for: page).elements == before)
    #expect(doc.notebook.pages.map(\.size) == [info.size, info.size])
    #expect(doc.notebook.pages.map(\.links) == links)
    #expect(throws: StorageError.self) { try doc.rotatePages([UUID()], clockwise: true) }
}

/// Ink that is not on the 1/1024 pt grid moves less than 1/1024 pt on the first turn; after that, turns are exact.
@Test func offGridInkSnapsOnceThenTurnsExactly() {
    let size = PageSize.a4
    let stroke = CanvasElement.stroke(Stroke(tool: .pen, color: .black, width: 2,
                                             points: [StrokePoint(x: 12.3456, y: 0.1), StrokePoint(x: 590.0001, y: 841.7), StrokePoint(x: -3.3333, y: 400.017)]))
    let text = CanvasElement.text(TextElement(frame: CGRect(x: 10.0003, y: 20.123, width: 99.9999, height: 33.3333), text: "x"))
    func cycle(_ e: CanvasElement) -> CanvasElement {
        var out = e, current = size
        for _ in 0..<4 {
            out = PageRotation.turned(out, in: current, quarterTurns: 1)
            current = PageRotation.rotatedSize(current, quarterTurns: 1)
        }
        return out
    }
    let once = cycle(stroke)
    guard case .stroke(let a) = stroke, case .stroke(let b) = once else { Issue.record("not strokes"); return }
    for (p, q) in zip(a.points, b.points) {
        #expect(abs(p.x - q.x) < 1.0 / 1024 && abs(p.y - q.y) < 1.0 / 1024)
    }
    #expect(cycle(once) == once)
    let boxOnce = cycle(text)
    #expect(cycle(boxOnce) == boxOnce)
    guard case .text(let t0) = text, case .text(let t1) = boxOnce else { Issue.record("not text"); return }
    #expect(abs(t0.frame.minX - t1.frame.minX) < 0.002 && abs(t0.frame.width - t1.frame.width) < 0.002)
    // Turning back the other way is exact too, from the grid.
    let cw = PageRotation.turned(once, in: size, quarterTurns: 1)
    #expect(PageRotation.turned(cw, in: PageRotation.rotatedSize(size, quarterTurns: 1), quarterTurns: -1) == once)
}

// MARK: Undo

@Test @MainActor func undoRestoresARotationOfSeveralPagesExactlyInOneStep() async throws {
    let (store, doc, page, other) = try turnFixture()
    await doc.loadUndo()   // undo.json is written only once it was read
    let contents = try [page, other].map { try doc.content(for: $0).elements }
    let sizes = doc.notebook.pages.map(\.size)
    let links = doc.notebook.pages.map(\.links)

    try doc.rotatePages([page, other], clockwise: false)
    let turnedContents = try [page, other].map { try doc.content(for: $0).elements }
    let turnedSizes = doc.notebook.pages.map(\.size)
    let turnedLinks = doc.notebook.pages.map(\.links)
    #expect(turnedSizes == sizes.map { PageSize(width: $0.height, height: $0.width) })
    #expect(turnedContents[0] != contents[0] && turnedLinks != links)

    let undone = try doc.undo()
    #expect(undone?.skipped == 0)
    #expect(try [page, other].map { try doc.content(for: $0).elements } == contents)
    #expect(doc.notebook.pages.map(\.size) == sizes)
    #expect(doc.notebook.pages.map(\.links) == links)

    try doc.redo()
    #expect(try [page, other].map { try doc.content(for: $0).elements } == turnedContents)
    #expect(doc.notebook.pages.map(\.size) == turnedSizes)
    #expect(doc.notebook.pages.map(\.links) == turnedLinks)

    // The undo entry survives a relaunch (undo.json), and the turn is saved.
    try doc.save()
    let reopened = try freshStore(store.rootURL).openNotebook(doc.notebook.id)
    await reopened.loadUndo()
    #expect(reopened.notebook.formatVersion == Notebook.currentFormatVersion)
    #expect(reopened.notebook.pages.map(\.size) == turnedSizes)
    #expect(try reopened.undo()?.skipped == 0)
    #expect(reopened.notebook.pages.map(\.size) == sizes)
    #expect(try reopened.content(for: page).elements == contents[0])
}

// MARK: Sync

@Test @MainActor func aRotationSyncsAndConcurrentTurnsConverge() throws {
    let (sa, a, sb, b, page) = try twoDevices()
    try a.apply(.add([inkStroke(40, points: 5), .text(TextElement(frame: CGRect(x: 80, y: 90, width: 200, height: 30), text: "Hi"))]), to: page)
    try push(sa, a, into: sb, b)

    try a.rotatePages([page], clockwise: true)
    #expect(sa.sync.pending.contains(.page(a.notebook.id, page)))
    try push(sa, a, into: sb, b)
    #expect(b.notebook.pages[0].size == a.notebook.pages[0].size)
    #expect(try b.content(for: page).elements == a.content(for: page).elements)
    try push(sb, b, into: sa, a)
    #expect(try canonicalSnapshot(a) == canonicalSnapshot(b))

    // Both devices turn the same page at once, opposite ways: one turn wins whole (size and ink from the same
    // device, since one action is one stamp), and both end up identical.
    try a.rotatePages([page], clockwise: true)
    try b.rotatePages([page], clockwise: false)
    let aSize = a.notebook.pages[0].size, bSize = b.notebook.pages[0].size
    let aInk = try a.content(for: page).elements, bInk = try b.content(for: page).elements
    #expect(aInk != bInk)
    try push(sa, a, into: sb, b)
    try push(sb, b, into: sa, a)
    #expect(try canonicalSnapshot(a) == canonicalSnapshot(b))
    let size = a.notebook.pages[0].size
    let ink = try a.content(for: page).elements
    #expect((size == aSize && ink == aInk) || (size == bSize && ink == bInk))
    try checkInvariants(a, "a")
    try checkInvariants(b, "b")
}

@Test @MainActor func aTurnedPDFPageSyncsAndAHalfTurnSyncsToo() throws {
    let (sa, a, sb, b, page) = try twoDevices(pdf: markerPDF())

    try a.rotatePages([page], clockwise: true)
    #expect(a.notebook.pages[0].pdfBacking?.rotation == 1 && a.notebook.pages[0].size == PageSize(width: 100, height: 200))
    try push(sa, a, into: sb, b)
    #expect(b.notebook.pages[0].pdfBacking?.rotation == 1 && b.notebook.pages[0].size == PageSize(width: 100, height: 200))

    // A half turn keeps the size; the turn is in the size register, so it still reaches the other device.
    try a.rotatePages([page], clockwise: true)
    try a.rotatePages([page], clockwise: true)
    #expect(a.notebook.pages[0].pdfBacking?.rotation == 3 && a.notebook.pages[0].size == PageSize(width: 100, height: 200))
    try push(sa, a, into: sb, b)
    #expect(b.notebook.pages[0].pdfBacking?.rotation == 3)
    try push(sb, b, into: sa, a)
    #expect(try canonicalSnapshot(a) == canonicalSnapshot(b))
}

/// The size register with a PDF turn in it is still a lawful join: (size, turn) pairs from six writes, the last two
/// sharing a stamp (the only real source of ties), joined in every order.
@Test func pageShapeJoinIsLawful() {
    let ref = PDFPageRef(assetID: String(repeating: "b", count: 64), pageIndex: 0)
    let wide = PageSize(width: 200, height: 100), tall = PageSize(width: 100, height: 200)
    let values: [(size: PageSize, turn: Int)] = [(wide, 0), (tall, 1), (wide, 2), (wide, 0), (tall, 3), (tall, 1)]
    for seed in 0..<200 as Range<UInt64> {
        var rng = SplitMix64(seed: seed)
        let id = UUID(), writes = registerWrites(values, &rng)
        func state(_ rng: inout SplitMix64) -> PageState {
            let (value, stamp) = writes.randomElement(using: &rng)!
            var turned = ref
            turned.rotation = value.turn
            let info = PageInfo(id: id, size: value.size, pdfBacking: turned, createdAt: Date(timeIntervalSinceReferenceDate: 0))
            var meta = PageMeta(order: OrderKey("a0"), stamp: .zero)
            meta.sizeS = stamp
            return PageState(info: info, meta: meta)
        }
        checkJoinLaws(seed, state) { $0.joined($1) }
        let x = state(&rng), y = state(&rng)
        let w = x.joined(y)
        let fromX: Bool = w.info.size == x.info.size && w.info.pdfBacking == x.info.pdfBacking
        let fromY: Bool = w.info.size == y.info.size && w.info.pdfBacking == y.info.pdfBacking
        #expect(fromX || fromY, "size and turn come from one write, seed \(seed)")
    }
}

// MARK: Ink off the page

/// A stroke low on an upright A4 page: below the edge once the page is turned to landscape.
private func lowStroke() -> CanvasElement {
    .stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 100, y: 700), StrokePoint(x: 140, y: 760)]))
}

/// The ids of a device's ink that sits wholly off its first page.
@MainActor
private func offPage(_ doc: NotebookDocument) throws -> [UUID] {
    let info = doc.notebook.pages[0]
    return PageRotation.offPageElements(try doc.content(for: info.id).elements, page: info)
}

/// Device B writes on the upright page while device A turns it. Element registers know nothing of turns, so B's ink
/// lands in the old orientation, below the turned page's edge. Nothing deletes or moves it: both devices hold the same
/// ink and list it as off the page; "Bring It Back" on either one turns it on, and both end up identical with it there.
@Test @MainActor func inkWrittenAtTheSameMomentAsATurnIsShownAndBroughtBackOnEveryDevice() throws {
    let (sa, a, sb, b, page) = try twoDevices()
    let upright = a.notebook.pages[0].size
    try a.apply(.add([inkStroke(40, points: 5)]), to: page)
    try push(sa, a, into: sb, b)

    try a.rotatePages([page], clockwise: true)
    let late = lowStroke()
    try b.apply(.add([late]), to: page)
    try push(sa, a, into: sb, b)
    try push(sb, b, into: sa, a)
    #expect(try canonicalSnapshot(a) == canonicalSnapshot(b))
    for d in [a, b] {
        let info = d.notebook.pages[0]
        let elements = try d.content(for: page).elements
        #expect(info.size == PageRotation.rotatedSize(upright, quarterTurns: 1))
        #expect(elements.contains { $0.id == late.id }, "never deleted")
        #expect(try offPage(d) == [late.id])
        #expect(PageRotation.fittingTurns(elements, page: info) == [1, 3])
    }

    #expect(try b.bringInkOntoPage(page, quarterTurns: 1) == 1)
    try push(sb, b, into: sa, a)
    #expect(try canonicalSnapshot(a) == canonicalSnapshot(b))
    let want: CanvasElement = PageRotation.turned(late, in: upright, quarterTurns: 1)
    for d in [a, b] {
        #expect(try offPage(d).isEmpty)
        let back: CanvasElement? = try d.content(for: page).elements.first(where: { $0.id == late.id })
        #expect(back == want)
    }
    // One undo step, and nothing else on the page moved.
    #expect(try b.bringInkOntoPage(page, quarterTurns: 1) == 0)
    try b.undo()
    #expect(try offPage(b) == [late.id])
    try checkInvariants(a, "a")
    try checkInvariants(b, "b")
}

/// B erases a stroke; A hears of it, then turns the page (the erased stroke isn't on it, so it isn't turned). B's undo
/// puts the stroke back as it was erased, upright, below the turned page's edge: listed off the page on both devices,
/// then brought back on one, identically on both.
@Test @MainActor func anUndoThatMeetsARemoteTurnIsShownAndBroughtBack() throws {
    let (sa, a, sb, b, page) = try twoDevices()
    let upright = a.notebook.pages[0].size
    let deep = lowStroke()
    try a.apply(.add([deep]), to: page)
    try push(sa, a, into: sb, b)

    try b.apply(.remove([deep.id]), to: page)
    try push(sb, b, into: sa, a)
    try a.rotatePages([page], clockwise: true)
    try push(sa, a, into: sb, b)

    #expect(try b.undo()?.skipped == 0)
    try push(sb, b, into: sa, a)
    #expect(try canonicalSnapshot(a) == canonicalSnapshot(b))
    for d in [a, b] { #expect(try offPage(d) == [deep.id]) }

    #expect(try a.bringInkOntoPage(page, quarterTurns: 1) == 1)
    try push(sa, a, into: sb, b)
    #expect(try canonicalSnapshot(a) == canonicalSnapshot(b))
    let want: CanvasElement = PageRotation.turned(deep, in: upright, quarterTurns: 1)
    for d in [a, b] {
        #expect(try offPage(d).isEmpty)
        #expect(try d.content(for: page).elements == [want])
    }
    try checkInvariants(a, "a")
    try checkInvariants(b, "b")
}

// MARK: Page History

/// A version keeps the page's size and PDF turn. Restored onto a turned PDF page, a version from before the turn is
/// turned to the page's turn; a plain page takes the version's size back. A version without them (recorded before they
/// were) is put back as it is, and the off-page check then finds what a turn would have hidden.
@Test @MainActor func aHistoryRestoreTurnsAVersionFromBeforeATurnToThePagesTurn() async throws {
    let store = try freshStore()
    let summary = try store.importPDF(data: markerPDF(), title: "Restore")   // one 200 x 100 pt page
    let doc = try store.openNotebook(summary.id)
    let clock = FakeClock()
    doc.now = { clock.now }
    let pdfPage = doc.notebook.pages[0].id
    let plain = try doc.addPage(size: .a4).id
    // Low on the right of the wide PDF page, low on the tall plain page: both beyond the edge if put back unturned.
    let low = CanvasElement.stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 150, y: 80), StrokePoint(x: 190, y: 95)]))
    let deep = lowStroke()
    try doc.apply(.add([low]), to: pdfPage)
    try doc.apply(.add([deep]), to: plain)
    clock.advance(120)
    try doc.rotatePages([pdfPage, plain], clockwise: true)   // the pause versions: both pages upright
    let turnedLow: [CanvasElement] = try doc.content(for: pdfPage).elements
    #expect(doc.notebook.pages[0].size == PageSize(width: 100, height: 200))

    // PDF page: the version is turned to the page's turn.
    let pdfVersion = try #require(await doc.versions(of: pdfPage).first { $0.reason == .pause })
    let pdfContent = try await doc.content(of: pdfVersion)
    #expect(pdfContent.elements == [low])
    #expect(pdfContent.shape == PageShape(size: PageSize(width: 200, height: 100), pdfRotation: 0))
    try doc.apply(.remove([low.id]), to: pdfPage)
    try await doc.restore(pdfVersion)
    #expect(try doc.content(for: pdfPage).elements == turnedLow)
    #expect(PageShape(doc.notebook.pages[0]) == PageShape(size: PageSize(width: 100, height: 200), pdfRotation: 1))
    #expect(try offPage(doc).isEmpty)
    let pdfCopy = try await doc.restoreAsCopy(pdfVersion)
    #expect(pdfCopy.pdfBacking?.rotation == 1 && pdfCopy.size == PageSize(width: 100, height: 200))
    #expect(try doc.content(for: pdfCopy.id).elements.map(\.bounds) == turnedLow.map(\.bounds))

    // Plain page: the page takes the version's size back with it, as one undo step.
    let plainVersion = try #require(await doc.versions(of: plain).first { $0.reason == .pause })
    #expect(try await doc.content(of: plainVersion).shape == PageShape(size: .a4, pdfRotation: 0))
    let turnedPlain: [CanvasElement] = try doc.content(for: plain).elements
    try await doc.restore(plainVersion)
    #expect(doc.notebook.pages.first(where: { $0.id == plain })?.size == .a4)
    #expect(try doc.content(for: plain).elements == [deep])
    try doc.undo()
    #expect(doc.notebook.pages.first(where: { $0.id == plain })?.size == PageRotation.rotatedSize(.a4, quarterTurns: 1))
    #expect(try doc.content(for: plain).elements == turnedPlain)
    let plainCopy = try await doc.restoreAsCopy(plainVersion)
    #expect(plainCopy.size == .a4)

    // A version without a shape (recorded before it was) is used as it is: here it lands off the turned page, where
    // the editor finds it and turns it back on.
    try doc.restore(pdfPage, to: [low], paper: doc.notebook.pages[0].paper, links: nil, shape: nil)
    #expect(try offPage(doc) == [low.id])
    let unturned: [CanvasElement] = try doc.content(for: pdfPage).elements
    #expect(PageRotation.fittingTurns(unturned, page: doc.notebook.pages[0]) == [1, 3])
    #expect(try doc.bringInkOntoPage(pdfPage, quarterTurns: 1) == 1)
    #expect(try doc.content(for: pdfPage).elements == turnedLow)
}

// MARK: PDF pages

@Test func aTurnedPDFPageRendersTurned() throws {
    let (url, id) = try assetFile(markerPDF())
    let renderer = PDFPageRenderer()
    let wide = CGSize(width: 200, height: 100), tall = CGSize(width: 100, height: 200)
    // Marker centre after 0...3 clockwise turns, in points: (20, 85), (15, 20), (180, 15), (85, 180); doubled below.
    let cases: [(turn: Int, size: CGSize, x: Int, y: Int)] = [(0, wide, 40, 170), (1, tall, 30, 40), (2, wide, 360, 30), (3, tall, 170, 360)]
    for c in cases {
        let ref = PDFPageRef(assetID: id, pageIndex: 0, rotation: c.turn)
        let tile = try renderer.renderTile(ref, assetURL: url, rect: CGRect(origin: .zero, size: c.size), scale: 2)
        #expect(tile.width == Int(c.size.width * 2) && tile.height == Int(c.size.height * 2), "turn \(c.turn)")
        #expect(isRed(tile, c.x, c.y), "turn \(c.turn)")
        if c.turn != 0 { #expect(isWhite(tile, 40, 170), "turn \(c.turn): not where the unturned page has it") }
        let preview = try renderer.preview(ref, assetURL: url, maxPixelSize: 100)
        #expect(preview.width == Int(c.size.width / 2) && preview.height == Int(c.size.height / 2), "turn \(c.turn)")
    }
    // Through PageRenderer too (thumbnails and the PDF export).
    let page = PageInfo(size: PageSize(width: 100, height: 200), pdfBacking: PDFPageRef(assetID: id, pageIndex: 0, rotation: 1))
    let thumb = try #require(PageRenderer.thumbnail(page: page, content: PageContent(pageID: page.id), maxPixelSize: 400,
                                                   pdf: { try? renderer.document($0, at: url) }))
    #expect(isRed(thumb, 30, 40) && isWhite(thumb, 40, 170))
}

@Test @MainActor func aTurnedPDFPageKeepsItsTurnOnDiskInSearchAndInBothExports() async throws {
    let store = try freshStore(), root = store.rootURL
    let summary = try store.importPDF(data: markerPDF(), title: "Turned")
    let doc = try store.openNotebook(summary.id)
    let pageID = doc.notebook.pages[0].id
    try doc.apply(.add([inkStroke(20, points: 4)]), to: pageID)
    let content = try doc.content(for: pageID)
    let upright = doc.notebook.pages[0]
    let pdfHash = SearchIndexer.hash(.pdf, page: upright, content: content)
    let inkHash = SearchIndexer.hash(.handwriting, page: upright, content: content)

    try doc.rotatePages([pageID], clockwise: false)
    let left = doc.notebook.pages[0]
    #expect(left.pdfBacking?.rotation == 3 && left.size == PageSize(width: 100, height: 200))
    // Search reads the page again: the PDF hash has the turn, the ink hash the turned points.
    #expect(SearchIndexer.hash(.pdf, page: left, content: content) != pdfHash)
    let turnedContent = try doc.content(for: pageID)
    #expect(SearchIndexer.hash(.handwriting, page: left, content: turnedContent) != inkHash)
    // A half turn keeps the size, and the hash still changes.
    try doc.rotatePages([pageID], clockwise: true)
    try doc.rotatePages([pageID], clockwise: true)
    let right = doc.notebook.pages[0]
    #expect(right.pdfBacking?.rotation == 1 && right.size == left.size)
    #expect(SearchIndexer.hash(.pdf, page: right, content: content) != SearchIndexer.hash(.pdf, page: left, content: content))
    try doc.save()
    let saved = try Layout.readNotebook(Layout.package(root, summary.id))
    #expect(saved.formatVersion == Notebook.currentFormatVersion && saved.pages[0].pdfBacking?.rotation == 1)
    let raw = try String(contentsOf: Layout.notebookFile(Layout.package(root, summary.id)), encoding: .utf8)
    #expect(raw.contains("\"rotation\""))

    // The flattened PDF draws the page turned, at the turned size.
    let out = root.appending(path: "turned.pdf")
    try await NotebookExporter.exportPDF(try store.exportSource(summary.id), to: out)
    let exported = try #require(CGPDFDocument(out as CFURL)?.page(at: 1))
    let box = exported.getBoxRect(.mediaBox)
    #expect(abs(box.width - 100) < 0.01 && abs(box.height - 200) < 0.01)
    let rendered = try PDFPageRenderer.render(exported, rect: CGRect(x: 0, y: 0, width: 100, height: 200), scale: 2)
    #expect(isRed(rendered, 30, 40) && isWhite(rendered, 40, 170))

    // The bundle keeps the turn (and says version 2, so an older reader refuses it rather than misreads it).
    let bundle = try await NotebookExporter.exportBundle(try store.exportSource(summary.id), into: root)
    let pageJSON = try readJSON(bundle.appending(path: "pages/1.json"))
    #expect(pageJSON["formatVersion"] as? Int == 2)
    let pdfJSON = pageJSON["pdf"] as? [String: Any]
    #expect(pdfJSON?["rotation"] as? Int == 1)
    let manifest = try readJSON(bundle.appending(path: "manifest.json"))
    #expect(manifest["formatVersion"] as? Int == 2)
    let imported = try await store.importBundle(at: bundle).notebook
    let back = try store.openNotebook(imported.id)
    #expect(back.notebook.pages[0].pdfBacking?.rotation == 1 && back.notebook.pages[0].size == PageSize(width: 100, height: 200))
    let importedBounds: [CGRect] = try back.content(for: back.notebook.pages[0].id).elements.map(\.bounds)
    let ownBounds: [CGRect] = try doc.content(for: pageID).elements.map(\.bounds)
    #expect(importedBounds == ownBounds)
}

// MARK: 800 % zoom

/// What a tile layer asks for at 800 %: 512 px tiles at 64 px per point (13-inch iPad: fit width x 8 is about 17x,
/// the 32x detail level, x2 screen). PDF and ink are both drawn at that scale, not upscaled: an edge goes from colour
/// to white within a quarter point (16 px), where a 2x tile scaled up would blur across 32 px.
@Test func tilesAt800PercentAreRenderedAtScaleNotUpscaled() throws {
    let (url, id) = try assetFile(markerPDF())
    let ref = PDFPageRef(assetID: id, pageIndex: 0)
    // The marker's right edge is at x = 30 pt; an 8 x 8 pt tile from x = 26 puts it at 4 pt = 256 px.
    let tile = try PDFPageRenderer().renderTile(ref, assetURL: url, rect: CGRect(x: 26, y: 82, width: 8, height: 8), scale: 64)
    #expect(tile.width == 512 && tile.height == 512)
    #expect(isRed(tile, 256 - 16, 256) && isWhite(tile, 256 + 16, 256))

    // Ink: a ball-pen stroke 4 pt wide along y = 100; its top edge (near y = 98 pt) crosses a tile from y = 94.
    // Drawn at 64 px per point, white turns to ink within a few pixels; a 2x tile scaled up 32 times would take ~32.
    let page = PageInfo(size: .a4)
    let ink = Stroke(tool: .pen, color: .black, width: 4, points: [StrokePoint(x: 50, y: 100), StrokePoint(x: 150, y: 100)], penStyle: .ball)
    let content = PageContent(pageID: page.id, elements: [.stroke(ink)])
    let inkImage = try #require(inkTile(page, content, rect: CGRect(x: 90, y: 94, width: 8, height: 8), scale: 64))
    #expect(inkImage.width == 512)
    let edge = try #require(edgeWidth(inkImage, column: 256))
    #expect(edge <= 4, "edge took \(edge) px")
}

@Suite(.serialized, .enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"))
struct ZoomBenchmarks {
    /// Zoom re-render (milestone M2 target: settles under 100 ms): one 512 px PDF tile at 8 px per point, then a screenful at
    /// 800 % on a 13-inch iPad (2752 x 2064 px: 6 x 5 = 30 tiles at 64 px per point), PDF and ink, on three workers as
    /// the app's tile layers use. Memory is the tiles on screen, 1 MB each, at any zoom.
    @Test func benchmarkZoom800TileRerender() throws {
        let (url, id) = try assetFile(bigPDF)
        let ref = PDFPageRef(assetID: id, pageIndex: 0)
        let renderer = PDFPageRenderer()
        _ = try renderer.document(ref.assetID, at: url)
        let clock = ContinuousClock()

        let eight: Duration = try clock.measure {
            _ = try renderer.renderTile(ref, assetURL: url, rect: CGRect(x: 40, y: 40, width: 64, height: 64), scale: 8)
        }
        // A screenful in the middle of the page at 64 px per point: tiles of 8 x 8 pt.
        let rects: [CGRect] = (0..<30).map { (i: Int) -> CGRect in
            CGRect(x: 250 + CGFloat(i % 6) * 8, y: 350 + CGFloat(i / 6) * 8, width: 8, height: 8)
        }
        let page = PageInfo(size: .letter)
        let content = PageContent(pageID: page.id, elements: benchPageElements(seed: 1))
        let serial: Duration = try clock.measure {
            for r in rects {
                _ = try renderer.renderTile(ref, assetURL: url, rect: r, scale: 64)
                _ = inkTile(page, content, rect: r, scale: 64)
            }
        }
        let parallel: Duration = clock.measure {
            DispatchQueue.concurrentPerform(iterations: 3) { (worker: Int) in
                for (i, r) in rects.enumerated() where i % 3 == worker {
                    _ = try? renderer.renderTile(ref, assetURL: url, rect: r, scale: 64)
                    _ = inkTile(page, content, rect: r, scale: 64)
                }
            }
        }
        let megabytes: Int = rects.count * 512 * 512 * 4 / 1_048_576
        print(String(format: "[bench] PDF tile 512 px at 8x: %.1f ms", ms(eight)))
        print(String(format: "[bench] zoom 800%% re-render, 30 tiles (PDF + ink) at 64 px/pt: %.1f ms serial, %.1f ms on 3 workers; tiles on screen %d MB",
                     ms(serial), ms(parallel), megabytes))
        #expect(ms(parallel) < 5000)
    }
}

@Test func editorZoomStepsRetraceAndClamp() {
    #expect(EditorZoom.zoomIn(1) == 1.25)
    #expect(EditorZoom.zoomIn(2) == 2.5)
    #expect(EditorZoom.zoomIn(4) == 5)
    #expect(EditorZoom.zoomIn(8) == 8)
    #expect(EditorZoom.zoomOut(2) == 1.75)
    #expect(EditorZoom.zoomOut(2.5) == 2)
    #expect(EditorZoom.zoomOut(5) == 4)
    #expect(EditorZoom.zoomOut(0.5) == 0.5)
    // Fit width to 800 % is 12 steps, and back down retraces them.
    var zoom: CGFloat = 1, steps = 0
    while zoom < EditorZoom.maximum { zoom = EditorZoom.zoomIn(zoom); steps += 1 }
    #expect(steps == 12)
    while zoom > 1 { zoom = EditorZoom.zoomOut(zoom); steps -= 1 }
    #expect(steps == 0)
    #expect(EditorZoom.clamped(.nan) == 1)
    #expect(EditorZoom.label(1.2499) == "125%")
}

/// THE-141: a pinch past 50 % or 800 % slows down instead of stopping dead.
@Test func zoomGivesWayPastItsLimits() {
    for zoom in [0.5, 1, 3.7, 8] as [CGFloat] { #expect(EditorZoom.stretched(zoom) == zoom) }
    var last: CGFloat = 0
    for step in 0...400 {
        let shown = EditorZoom.stretched(0.05 * pow(1.02, CGFloat(step)))
        #expect(shown > last, "always follows the fingers")
        last = shown
    }
    // Caught in mid-ease, the page keeps the size it has.
    for zoom in [0.1, 0.4, 0.5, 1, 8, 9, 20] as [CGFloat] { #expect(abs(EditorZoom.unstretched(EditorZoom.stretched(zoom)) / zoom - 1) < 0.0001) }
    #expect(EditorZoom.stretched(1000) < 12 && EditorZoom.stretched(0.0001) > 1 / 3.01)
    #expect(EditorZoom.stretched(8.8) > 8 && EditorZoom.stretched(8.8) < 8.8)
    #expect(EditorZoom.stretched(.nan) == 1 && EditorZoom.stretched(0) == 1)
}

@Test func aPinchRestsOnFitWidthAndOnTheLimits() {
    for near in [0.94, 0.99, 1, 1.03, 1.06] as [CGFloat] { #expect(EditorZoom.released(near) == 1) }
    for kept in [0.6, 0.93, 1.07, 2, 7] as [CGFloat] { #expect(EditorZoom.released(kept) == kept) }
    #expect(EditorZoom.released(7.27) == 8 && EditorZoom.released(11) == 8)
    #expect(EditorZoom.released(0.52) == 0.5 && EditorZoom.released(0.2) == 0.5)
    #expect(EditorZoom.released(.nan) == 1)
}
