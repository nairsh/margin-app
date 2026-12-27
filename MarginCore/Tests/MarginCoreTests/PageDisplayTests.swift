import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// What an open page shows and which part of it is drawn again (THE-41, THE-42).
@MainActor
struct PageDisplayTests {
    private let page = PageInfo()

    private func stroke(_ x: Float, _ y: Float = 50) -> CanvasElement {
        .stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: x, y: y), StrokePoint(x: x + 10, y: y + 10)]))
    }
    private func photo(_ asset: String, x: CGFloat = 300) -> CanvasElement {
        .image(ImageElement(frame: CGRect(x: x, y: 400, width: 80, height: 60), assetID: asset))
    }
    private func snapshot(_ elements: [CanvasElement], revision: UInt64 = 1, hint: (revision: UInt64, rect: CGRect)? = nil) -> PageSnapshot {
        PageSnapshot(content: PageContent(pageID: page.id, elements: elements), revision: revision, hint: hint)
    }
    private func frame(_ snapshot: PageSnapshot, page: PageInfo? = nil, hidden: UUID? = nil) -> PageDrawing {
        PageDrawing(page: page ?? self.page, snapshot: snapshot, hiddenElementIDs: hidden.map { [$0] } ?? [])
    }
    private var wholePage: CGRect { CGRect(x: 0, y: 0, width: page.size.width, height: page.size.height) }

    // MARK: THE-41, the area drawn again

    /// Pen-up: SwiftUI passes the page's new date first, while the old ink is still shown. That must draw nothing,
    /// and the new ink must then draw exactly the hint.
    @Test func penUpDrawsNothingForTheDateAndThenOnlyTheHint() {
        let first = stroke(10), second = stroke(200)
        let old = snapshot([first], revision: 4)
        var touched = page
        touched.modifiedAt = page.modifiedAt.addingTimeInterval(5)
        #expect(frame(old, page: touched).redrawArea(after: frame(old)) == nil)

        // A rect the comparison would never give, so this shows that the hint was used.
        let hint = CGRect(x: 190, y: 40, width: 77, height: 33)
        let new = snapshot([first, second], revision: 5, hint: (5, hint))
        #expect(frame(new, page: touched).redrawArea(after: frame(old, page: touched)) == hint)
    }

    @Test func tagsLinksAndBookmarksDrawNothing() {
        var changed = page
        changed.bookmark = "Here"
        changed.tagIDs = [UUID()]
        let shown = snapshot([stroke(10)])
        #expect(frame(shown, page: changed).redrawArea(after: frame(shown)) == nil)
    }

    @Test func paperSizeAndPDFTurnDrawTheWholePage() {
        let shown = snapshot([stroke(10)])
        var paper = page, size = page, turned = page
        paper.paper.pattern = paper.paper.pattern == .grid ? .blank : .grid
        size.size = PageSize(width: page.size.height, height: page.size.width)
        turned.pdfBacking = PDFPageRef(assetID: "pdf", pageIndex: 0)
        #expect(frame(shown, page: paper).redrawArea(after: frame(shown)) == wholePage)
        #expect(frame(shown, page: size).redrawArea(after: frame(shown)) == CGRect(x: 0, y: 0, width: page.size.height, height: page.size.width))
        #expect(frame(shown, page: turned).redrawArea(after: frame(shown)) == wholePage)
    }

    /// Two quick edits before the first is shown: the newest hint covers only the second one.
    @Test func aSkippedRevisionComparesInsteadOfTrustingTheHint() throws {
        let a = stroke(10), b = stroke(200), c = stroke(400)
        let hint = c.bounds.insetBy(dx: -2, dy: -2)
        let area = try #require(frame(snapshot([a, b, c], revision: 6, hint: (6, hint))).redrawArea(after: frame(snapshot([a], revision: 4))))
        #expect(area.contains(b.bounds) && area.contains(c.bounds))
        #expect(!area.intersects(a.bounds))
    }

    /// The compared area is the old and the new place, with the same 2-point margin the hint has.
    @Test func aMovedStrokeDrawsItsOldAndNewPlace() {
        let stroke = Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 10, y: 50), StrokePoint(x: 20, y: 60)])
        var moved = stroke
        moved.points = [StrokePoint(x: 200, y: 50), StrokePoint(x: 210, y: 60)]
        let area = frame(snapshot([.stroke(moved)], revision: 9)).redrawArea(after: frame(snapshot([.stroke(stroke)], revision: 4)))
        #expect(area == stroke.bounds.union(moved.bounds).insetBy(dx: -2, dy: -2))
    }

    /// A hint for another revision (a merge has none of its own) is not used.
    @Test func aHintForAnotherRevisionIsDropped() throws {
        let a = stroke(10), b = stroke(200)
        let new = snapshot([a, b], revision: 5, hint: (4, CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(new.dirty == nil)
        let area = try #require(frame(new).redrawArea(after: frame(snapshot([a], revision: 4))))
        #expect(area.contains(b.bounds))
    }

    @Test func aNewOrderDrawsTheWholePage() {
        let a = stroke(10), b = stroke(12)
        #expect(frame(snapshot([b, a], revision: 9)).redrawArea(after: frame(snapshot([a, b], revision: 4))) == wholePage)
    }

    /// Audio follow mode hides strokes, so neither entering, moving in nor leaving it may use the hint.
    @Test func followModeNeverUsesTheHint() throws {
        let a = stroke(10), b = stroke(200), c = stroke(400)
        let all = snapshot([a, b], revision: 4)
        let onlyA = all.showing(strokes: [a.id])
        #expect(onlyA.content.elements == [a])
        #expect(all.showing(strokes: nil).revision == 4)
        #expect(snapshot([a], revision: 5, hint: (5, a.bounds)).showing(strokes: [a.id]).dirty == nil)
        // The player closes in the same update as an edit: b is back and c is new.
        let edited = snapshot([a, b, c], revision: 5, hint: (5, c.bounds))
        let area = try #require(frame(edited).redrawArea(after: frame(onlyA)))
        #expect(area.contains(b.bounds) && area.contains(c.bounds))
    }

    @Test func followModeKeepsPhotosAndText() {
        let picture = photo("p")
        #expect(snapshot([stroke(10), picture]).showing(strokes: []).content.elements == [picture])
    }

    @Test func openingATextBoxDrawsOnlyThatBox() throws {
        let box = CanvasElement.text(TextElement(frame: CGRect(x: 50, y: 300, width: 100, height: 40), text: "Hi", fontSize: 12, color: .black))
        let shown = snapshot([stroke(10), box])
        let expected = box.bounds.insetBy(dx: -4, dy: -4)
        #expect(frame(shown, hidden: box.id).redrawArea(after: frame(shown)) == expected)
        #expect(frame(shown).redrawArea(after: frame(shown, hidden: box.id)) == expected)
        // A new box isn't on the page yet: hiding it changes nothing.
        #expect(frame(shown, hidden: UUID()).redrawArea(after: frame(shown)) == nil)
    }

    /// THE-136: a dragged selection leaves the tiles as a whole, and lands with its move in one update.
    @Test func draggedSelectionRedrawsWhereItWasAndWhereItLands() {
        let ink = stroke(10), picture = photo("p"), other = stroke(400)
        let ids: Set<UUID> = [ink.id, picture.id]
        func lifted(_ s: PageSnapshot) -> PageDrawing { PageDrawing(page: page, snapshot: s, hiddenElementIDs: ids) }
        let before = snapshot([ink, picture, other], revision: 4)
        let was = ink.bounds.insetBy(dx: -4, dy: -4).union(picture.bounds.insetBy(dx: -4, dy: -4))
        #expect(lifted(before).redrawArea(after: frame(before)) == was)
        // While it moves the same ids stay hidden: nothing to draw.
        #expect(lifted(before).redrawArea(after: lifted(before)) == nil)
        let moved = PageEditing.translate([ink, picture], dx: 50, dy: 60), hint = moved.reduce(CGRect.null) { $0.union($1.bounds) }
        #expect(frame(snapshot(moved + [other], revision: 5, hint: (5, hint))).redrawArea(after: lifted(before)) == was.union(hint))
    }

    /// The picture under the finger: only the selection, on nothing, also where it hangs over the page's edge.
    @Test func pictureHoldsOnlyTheSelection() throws {
        let box = CanvasElement.image(ImageElement(frame: CGRect(x: -40, y: 10, width: 80, height: 60), assetID: "p"))
        let area = box.bounds.insetBy(dx: -10, dy: -10)
        let image = try #require(PageRenderer.picture(of: [box], on: page, area: area, scale: 2))
        #expect(image.width == 200 && image.height == 160)
        func alpha(_ x: Int, _ y: Int) throws -> UInt8 {
            let data = try #require(image.dataProvider?.data as Data?)
            return data[y * image.bytesPerRow + x * 4 + 3]
        }
        #expect(try alpha(5, 5) == 0)
        #expect(try alpha(30, 80) == 255)   // left of the page
        #expect(try alpha(100, 80) == 255)
        #expect(PageRenderer.picture(of: [], on: page, area: .null, scale: 2) == nil)
    }

    @Test func aPhotoThatArrivesDrawsOnlyItsFrame() {
        let one = photo("one", x: 100), two = photo("two")
        let shown = snapshot([one, two])
        #expect(frame(shown).redrawArea(after: frame(shown), changedImages: ["two"]) == two.bounds.insetBy(dx: -2, dy: -2))
    }

    /// Deleting a photo also drops its picture: that must not turn into a whole-page redraw.
    @Test func deletingAPhotoDrawsOnlyTheHint() {
        let a = stroke(10), picture = photo("p")
        let hint = picture.bounds.insetBy(dx: -2, dy: -2)
        let area = frame(snapshot([a], revision: 5, hint: (5, hint))).redrawArea(after: frame(snapshot([a, picture], revision: 4)), changedImages: ["p"])
        #expect(area == hint)
    }

    /// The hint covers only the edit: a text box that closes, or a photo that arrives, in the same update is added to it.
    @Test func theHintIsJoinedWithTheTextBoxAndThePhoto() {
        let box = CanvasElement.text(TextElement(frame: CGRect(x: 50, y: 300, width: 100, height: 40), text: "Hi", fontSize: 12, color: .black))
        let picture = photo("p"), new = stroke(10)
        let old = frame(snapshot([box, picture], revision: 4), hidden: box.id)
        let edited = snapshot([box, picture, new], revision: 5, hint: (5, new.bounds))
        #expect(frame(edited).redrawArea(after: old) == new.bounds.union(box.bounds.insetBy(dx: -4, dy: -4)))
        #expect(frame(edited, hidden: box.id).redrawArea(after: old, changedImages: ["p"]) == new.bounds.union(picture.bounds.insetBy(dx: -2, dy: -2)))
    }

    /// Real edits, undo and redo, with some of them never shown: what is drawn again always covers what changed.
    @Test func everyChangeIsCoveredWhenEditsAreSkipped() throws {
        let store = try freshStore()
        let doc = try store.newNotebook("Edits").doc
        let info = doc.notebook.pages[0]
        func current() throws -> PageDrawing {
            PageDrawing(page: info, snapshot: PageSnapshot(content: try doc.content(for: info.id), revision: doc.pageRevision(for: info.id),
                                                         hint: doc.lastDirtyRect(for: info.id)), hiddenElementIDs: [])
        }
        var shown = try current(), seed: UInt64 = 7, usedHint = 0
        func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<400 {
            let elements = try doc.content(for: info.id).elements
            switch random(5) {
            case 0 where !elements.isEmpty: try doc.apply(.remove([elements[random(elements.count)].id]), to: info.id)
            case 1: try doc.undo()
            case 2: try doc.redo()
            default: try doc.apply(.add([stroke(Float(random(500)), Float(random(700)))]), to: info.id)
            }
            guard random(3) > 0 else { continue }   // not shown: the next edit came first
            let new = try current()
            let before = Set(shown.snapshot.content.elements), after = Set(new.snapshot.content.elements)
            let area = new.redrawArea(after: shown) ?? .null
            for element in before.symmetricDifference(after) { #expect(area.contains(element.bounds)) }
            if new.snapshot.dirty != nil, new.snapshot.revision == (shown.snapshot.revision ?? 0) + 1 { usedHint += 1 }
            shown = new
        }
        #expect(usedHint > 50)
    }

    // MARK: THE-42, photos

    /// Twelve photos, one new stroke: nothing is asked for again, and every photo stays up.
    @Test func aStrokeKeepsEveryPhotoAndDecodesNone() {
        let photos = (0..<12).map { photo("photo\($0)") }
        var display = PageDisplay<Int>()
        #expect(display.show(snapshot(photos)) { _ in nil } == (0..<12).map { "photo\($0)" })
        for i in 0..<12 { display.add(i, for: "photo\(i)") }
        var lookups = 0
        #expect(display.show(snapshot(photos + [stroke(10)], revision: 2)) { _ in lookups += 1; return nil } == [])
        #expect(lookups == 0)
        #expect(display.images.count == 12)
        #expect(display.snapshot?.revision == 2)
    }

    /// New content shows at once; only the new photo is missing. The same photo twice is one decode.
    @Test func onlyNewPhotosAreDecodedAndContentDoesNotWait() {
        var display = PageDisplay<Int>()
        _ = display.show(snapshot([photo("a")])) { _ in 1 }
        let missing = display.show(snapshot([photo("a"), photo("b"), photo("b", x: 10)], revision: 2)) { _ in nil }
        #expect(missing == ["b"])
        #expect(display.snapshot?.content.elements.count == 3)
        #expect(display.images == ["a": 1])
    }

    /// Undoing a deleted photo, or scrolling back: a photo still in the shared cache is there from the first draw.
    @Test func aCachedPhotoIsUsedAtOnce() {
        var display = PageDisplay<Int>()
        #expect(display.show(snapshot([photo("a")])) { $0 == "a" ? 7 : nil } == [])
        #expect(display.images == ["a": 7])
    }

    @Test func aDeletedPhotoIsReleasedAndItsLateDecodeIgnored() {
        var display = PageDisplay<Int>()
        _ = display.show(snapshot([photo("a"), photo("b")])) { _ in nil }
        display.add(1, for: "a")
        _ = display.show(snapshot([stroke(10)], revision: 2)) { _ in nil }
        #expect(display.images.isEmpty)
        display.add(2, for: "b")
        #expect(display.images.isEmpty)
        #expect(display.snapshot?.revision == 2)
    }

    /// An edit part-way through opening a page: finished photos stay, the others are still asked for. A photo that
    /// can't be read yet (its file is still syncing) is asked for again too.
    @Test func anEditWhileDecodingKeepsWhatIsDone() {
        var display = PageDisplay<Int>()
        let photos = [photo("a"), photo("b"), photo("c")]
        _ = display.show(snapshot(photos)) { _ in nil }
        display.add(1, for: "a")
        #expect(display.show(snapshot(photos + [stroke(10)], revision: 2)) { _ in nil } == ["b", "c"])
        #expect(display.images == ["a": 1])
    }

    /// Off screen: everything is freed, and a decode that ends afterwards brings nothing back.
    @Test func leavingThePageFreesEverything() {
        var display = PageDisplay<Int>()
        _ = display.show(snapshot([photo("a"), photo("b")])) { _ in nil }
        display.add(1, for: "a")
        display.clear()
        display.add(2, for: "b")
        #expect(display.snapshot == nil)
        #expect(display.images.isEmpty)
    }
}
