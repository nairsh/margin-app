import XCTest

/// A stroke that starts while something on screen still moves is saved whole and straight, and lies on the page exactly
/// where the finger was. Our own motions are 6 times slower here, so that a stroke surely starts in the middle of one.
@MainActor
final class GlideInkUITests: XCTestCase {
    private let app = XCUIApplication()
    /// An L with sides of 240 pt, in 1.2 s. If the page moved under it, its two sides would differ. `down`: the downward side
    /// first, for a page that would move up or down, which the first side has to catch.
    private let start = CGPoint(x: 420, y: 620), side: CGFloat = 240

    /// The library sidebar beside an open document.
    func testStrokesDrawnWhileTheLibrarySidebarMoves() throws {
        launch(Seed.demoNoPages)
        for delay in [0, 0, 0.3, 0.3] {
            let toggle = app.buttons["toggleSidebarButton"].firstMatch
            waitStill(toggle, timeout: 30)
            try drawAfterTapping(toggle, delay, "library sidebar")
        }
    }

    /// Focus mode takes the toolbar and the tab row away, and brings them back.
    func testStrokesDrawnWhileFocusModeEnds() throws {
        launch(Seed.tabs + ["-MarginShowPages", "NO"])
        for delay in [0, 0.3] {
            app.buttons["editorMoreButton"].tap()
            app.buttons["focusModeButton"].waitAndTap()
            let exit = app.buttons["exitFocusModeButton"]
            XCTAssertTrue(exit.appears(timeout: 5)); waitStill(exit, timeout: 30)
            try drawAfterTapping(exit, delay, "focus mode ending, with tabs", down: true)
        }
    }

    /// The Ask AI panel takes room from the page. The system animates it, at its own speed, so the stroke may miss the motion.
    func testStrokesDrawnWhileTheAskAIPanelCloses() throws {
        launch(Seed.ai() + ["-MarginShowPages", "NO"])
        for delay in [0, 0.1] {
            tapMoreItem("askAIPageMenuButton", app)
            let close = app.buttons["askAICloseButton"]
            XCTAssertTrue(close.appears(timeout: 5)); waitStill(close, timeout: 30)
            try drawAfterTapping(close, delay, "Ask AI closing")
        }
    }

    /// A document that opens. Before its page is there, a stroke isn't one.
    func testStrokesDrawnWhileADocumentOpens() throws {
        launch(Seed.demoNoPages)
        let before = inked
        for delay in [0.2, 0.5, 0.9] {
            tapHome(app)
            let tile = app.buttons["notebookTile_Welcome to Margin"].firstMatch
            XCTAssertTrue(tile.appears(timeout: 8)); waitStill(tile, timeout: 30)
            try drawAfterTapping(tile, delay, "document opening", orNothing: delay < 0.9)
        }
        XCTAssertGreaterThan(inked, before)
    }

    /// The app hangs for a second while the finger draws on. That isn't "draw and hold": the L would become a corner, stretched
    /// to where the finger is by then.
    func testAStrokeDrawnWhileTheAppHangsIsNoHeldShape() throws {
        launch(Seed.demoNoPages + ["-MarginStallsMidStroke", "YES"])
        for i in 1...3 { try draw("app hanging, stroke \(i)") }
    }

    /// Further down the page also has to scroll to keep its place when a sidebar or focus mode takes or gives back room.
    func testStrokesDrawnOnPage2DuringEveryTransition() throws { try drawOnPage2() }
    func testStrokesDrawnOnPage2AtNormalSpeed() throws { try drawOnPage2(slow: false) }
    func testStrokesDrawnOnPage2ZoomedIn() throws { try drawOnPage2(zoomed: true) }

    private func drawOnPage2(slow: Bool = true, zoomed: Bool = false) throws {
        launch(Seed.ai() + ["-MarginShowPages", "NO"], slow: slow)
        let pages = app.buttons["pageSidebarButton"].firstMatch
        pages.tap()
        XCTAssertTrue(app.buttons["pageThumbnail2"].appears(timeout: 5))
        waitStill(app.buttons["pageThumbnail2"])
        app.buttons["pageThumbnail2"].tap()
        XCTAssertTrue(wait("label BEGINSWITH %@", app.staticTexts["currentPageLabel"], "Page 2 "))
        deep = true
        if zoomed {
            let width = try settledPage().width
            app.typeKey("=", modifierFlags: .command)
            XCTAssertTrue(waitFor(timeout: 10) { self.canvas.frame.width > width * 1.1 }, "zoomed in")
        }
        _ = try settledPage(); pages.tap(); _ = try settledPage()
        // At rest: the page under the finger is page 2, and it has one stroke more from here on.
        Fingers.play([stroke(down: false)])
        inked = try lastStroke().count
        checkShape(try lastStroke(), on: try settledPage(), "page 2 at rest", down: false)
        for (open, close, name) in [("pageSidebarButton", "pageSidebarButton", "page sidebar"), ("toggleSidebarButton", "toggleSidebarButton", "library sidebar"),
                                    ("toolbarFocusModeButton", "exitFocusModeButton", "focus mode")] {
            for (i, delay) in [0, 0, 0.3, 0.3].enumerated() {
                let toggle = app.buttons[i % 2 == 0 ? open : close].firstMatch
                XCTAssertTrue(toggle.appears(timeout: 5), "\(name) \(i)"); waitStill(toggle, timeout: 30)
                _ = try settledPage()
                // Both ways up and down: the finger goes right first here, down first there.
                try drawAfterTapping(toggle, delay, "page 2\(zoomed ? " zoomed in" : ""), \(name) \(i % 2 == 0 ? "opening" : "closing"), \(slow ? "slow" : "normal speed")", down: i % 2 == 1)
            }
        }
    }

    /// The page glides to its new place and the sidebars slide in: neither jumps there. Element frames can't show it: they are the new ones at once.
    func testThePageGlidesWithTheSidebarsAndFocusMode() throws {
        launch(Seed.demoNoPages)
        let top = try settledPage()
        for (open, close) in [("pageSidebarButton", "pageSidebarButton"), ("toggleSidebarButton", "toggleSidebarButton"), ("toolbarFocusModeButton", "exitFocusModeButton")] {
            for id in [open, close] {
                func tap(_ id: String) -> Date {
                    let toggle = app.buttons[id].firstMatch
                    XCTAssertTrue(toggle.appears(timeout: 5), id); waitStill(toggle)
                    let place = CGPoint(x: toggle.frame.midX, y: toggle.frame.midY)
                    Fingers.play([[(0, place), (0.04, place)]])
                    return Date()
                }
                var gliding = ([UInt8](), [UInt8]()) as (page: [UInt8], sidebar: [UInt8]), still = gliding
                func moved(_ part: KeyPath<(page: [UInt8], sidebar: [UInt8]), [UInt8]>) -> Double {
                    let still = still[keyPath: part]
                    return Double(zip(gliding[keyPath: part], still).filter { abs(Int($0) - Int($1)) > 25 }.count) / Double(max(still.count, 1))
                }
                // A busy Mac can take the screenshot after the glide, which says nothing: back, and once more. One taken in time counts.
                for attempt in 1...3 {
                    let tapped = tap(id)
                    Thread.sleep(forTimeInterval: 0.4)
                    gliding = greys(pages: open == "pageSidebarButton")
                    let late = Date().timeIntervalSince(tapped)
                    Thread.sleep(forTimeInterval: 3)
                    still = greys(pages: open == "pageSidebarButton")
                    guard late > 1.5, moved(\.page) <= 0.01, attempt < 3 else { break }
                    print("GLIDE \(id): screenshot only after \(late) s, again")
                    _ = tap(id == open ? close : open)
                    Thread.sleep(forTimeInterval: 3)
                }
                print("GLIDE \(id): \(moved(\.page)) of the page, \(moved(\.sidebar)) of the sidebar differs")
                XCTAssertGreaterThan(moved(\.page), 0.01, "\(id): the page is on its way")
                // On the way out the page glides there too, which says nothing about the sidebar.
                if id == open, close != "exitFocusModeButton" { XCTAssertGreaterThan(moved(\.sidebar), 0.01, "\(id): the sidebar is on its way") }
            }
            XCTAssertEqual(try settledPage().minY, top.minY, accuracy: 1, "\(close): the page is where it was, at the top of the notebook")
        }
    }
    /// Grey values between both sidebars, and where the library's or the page sidebar is. The second screenshot: the first one after a pause can miss ink tiles.
    private func greys(pages: Bool) -> (page: [UInt8], sidebar: [UInt8]) {
        _ = app.screenshot()
        guard let image = app.screenshot().image.cgImage else { XCTFail("no screenshot"); return ([], []) }
        let scale = CGFloat(image.width) / app.windows.firstMatch.frame.width
        func grey(_ rect: CGRect) -> [UInt8] {
            let width = Int(rect.width), height = Int(rect.height)
            var grey = [UInt8](repeating: 0, count: width * height)
            guard let part = image.cropping(to: rect.applying(CGAffineTransform(scaleX: scale, y: scale))),
                  let context = CGContext(data: &grey, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { XCTFail("no pixels"); return [] }
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
            return grey
        }
        let right = app.windows.firstMatch.frame.width
        return (grey(CGRect(x: 300, y: 300, width: right - 540, height: 600)), grey(CGRect(x: pages ? right - 200 : 0, y: 140, width: 200, height: 500)))
    }

    /// The strokes are on another page than the first.
    private var deep = false
    private var canvas: XCUIElement {
        guard deep else { return app.pageCanvas }
        return app.otherElements.matching(identifier: "pageCanvas").allElementsBoundByIndex.first { $0.frame.contains(start) } ?? app.pageCanvas
    }

    private func launch(_ arguments: [String], slow: Bool = true) {
        _ = launchApp(arguments + ["-MarginSlowMotion", slow ? "YES" : "NO", "-MarginStrokePoints", "YES"])
        continueAfterFailure = true
        inked = (try? lastStroke().count) ?? 0
    }
    private var inked = 0

    private func drawAfterTapping(_ button: XCUIElement, _ delay: TimeInterval, _ name: String, down: Bool = false, orNothing: Bool = false) throws {
        let place = CGPoint(x: button.frame.midX, y: button.frame.midY)
        Fingers.play([[(0, place), (0.04, place)]])
        Thread.sleep(forTimeInterval: delay)
        try draw("\(name), pen \(delay) s after the tap", down: down, orNothing: orNothing)
    }
    private func draw(_ name: String, down: Bool = false, orNothing: Bool = false) throws {
        Fingers.play([stroke(down: down)])
        // Where the page stands once all is still. Not where it was before: that place can be another.
        XCTAssertTrue(app.pageCanvas.appears(timeout: 5))
        let page = try settledPage(), drawn = try lastStroke()
        if orNothing, drawn.count == inked { print("GLIDE \(name): too early for the page"); return }
        inked += 1
        XCTAssertEqual(drawn.count, inked, "\(name): one stroke, not lost or split")
        checkShape(drawn, on: page, name, down: down)
    }
    /// The stroke on a page that stood at `page` all the time.
    private func checkShape(_ drawn: DrawnStroke, on page: CGRect, _ name: String, down: Bool) {
        let toPage = drawn.page.width / page.width, ink = drawn.bounds.width - side * toPage
        print("GLIDE \(name): bounds \(drawn.bounds), ink \(ink), off by \(drawn.bounds.minX - (start.x - page.minX) * toPage + ink / 2), \(drawn.bounds.minY - (start.y - page.minY) * toPage + ink / 2), height \(drawn.bounds.height - drawn.bounds.width), \(drawn.points.count) samples, widest gap \(zip(drawn.points, drawn.points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }.max() ?? 0)")
        XCTAssertTrue((0...6).contains(ink), "\(name): width")
        XCTAssertEqual(drawn.bounds.height, drawn.bounds.width, accuracy: 2, "\(name): the page stood still while it was drawn")
        XCTAssertEqual(drawn.bounds.minX, (start.x - page.minX) * toPage - ink / 2, accuracy: 2, "\(name): x")
        XCTAssertEqual(drawn.bounds.minY, (start.y - page.minY) * toPage - ink / 2, accuracy: 2, "\(name): y")
        // Every sample on the L: a shape that a hold made of it can fill the same box.
        let from = CGPoint(x: (start.x - page.minX) * toPage, y: (start.y - page.minY) * toPage), length = side * toPage
        let off = drawn.points.map { point in
            let x = point.x - from.x, y = point.y - from.y, first = down ? y : x, second = down ? x : y
            return min(hypot(first - min(max(first, 0), length), second), hypot(first - length, second - min(max(second, 0), length)))
        }.max() ?? .infinity
        XCTAssertLessThan(off, 2, "\(name): on the L")
        guard off >= 2 else { return }
        print("GLIDE \(name): samples \(drawn.points)")
        // Undo gives back the ink a hold replaced. Its times say whether the finger really rested.
        app.buttons["undoButton"].firstMatch.tap()
        if let ink = try? lastStroke(), ink.count == drawn.count { print("GLIDE \(name): ink before a hold \(ink.points)") } else { inked -= 1 }
    }

    private func stroke(down: Bool) -> Fingers.Path {
        (0...24).map { i in
            let first = side * min(1, CGFloat(i) / 12), second = side * max(0, CGFloat(i) / 12 - 1)
            return (Double(i) * 0.05, CGPoint(x: start.x + (down ? second : first), y: start.y + (down ? first : second)))
        }
    }
    private func settledPage() throws -> CGRect {
        guard deep else { waitStill(app.pageCanvas, timeout: 30); return app.pageCanvas.frame }
        var last = CGRect.null
        XCTAssertTrue(waitFor(timeout: 30) { let frame = self.canvas.frame; defer { last = frame }; return frame == last }, "still moving")
        return last
    }
    private typealias DrawnStroke = (count: Int, bounds: CGRect, page: CGSize, points: [(x: CGFloat, y: CGFloat, time: CGFloat)])
    private func lastStroke() throws -> DrawnStroke {
        XCTAssertTrue(app.pageCanvas.appears(timeout: 5))
        let value = try XCTUnwrap(canvas.value as? String)
        func numbers(after key: String, _ separator: Character) throws -> [CGFloat] {
            let part = try XCTUnwrap(value.components(separatedBy: key).dropFirst().first, value).prefix { $0 != ";" }
            return part.split(separator: separator).compactMap { Double($0).map { CGFloat($0) } }
        }
        let count = try XCTUnwrap(Int(value.prefix { $0.isNumber }), value)
        let b = try numbers(after: "lastStroke=", ","), p = try numbers(after: "size=", "x")
        let points = value.components(separatedBy: "points=").dropFirst().first?.prefix { $0 != ";" }.split(separator: " ")
            .map { $0.split(separator: ",").compactMap { Double($0).map { CGFloat($0) } } }.filter { $0.count == 3 }.map { (x: $0[0], y: $0[1], time: $0[2]) } ?? []
        return (count, CGRect(x: b[0], y: b[1], width: b[2], height: b[3]), CGSize(width: p[0], height: p[1]), points)
    }
}
