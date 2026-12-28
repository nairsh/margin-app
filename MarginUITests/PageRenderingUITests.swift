import XCTest
import UIKit

/// The page stays drawn when a bar opens above the pages (the find bar, which resizes the page area) and closes again.
/// Also the first ink on a PDF page.
/// Data of the first test: `Seed.ai()`; page 1 is ruled paper with text and ink, so a drawn page has ruled lines all over and a blank
/// one is plain white.
@MainActor
final class PageRenderingUITests: XCTestCase {

    func testPageDrawsUnderFindBar() {
        let app = launchApp(Seed.ai(), canvasTimeout: nil)
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 15))
        XCTAssertTrue(waitForInk(app, canvas), "page draws before the bar opens")
        shot("page-before-find-bar", app)

        for round in 1...2 {
            // No matches, so nothing scrolls: only the bar changes the page area.
            openFind(app, typing: "zyzzyva")
            let drawn = waitForInk(app, canvas)
            shot("page-under-find-bar-\(round)", app)
            XCTAssertTrue(drawn, "round \(round): still drawn under the find bar")
            app.buttons["findDone"].tap()
            XCTAssertTrue(wait("exists == false", app.otherElements["findBar"]))
            XCTAssertTrue(waitForInk(app, canvas), "round \(round): drawn after the bar closes")
        }
        shot("page-after-find-bar", app)
    }

    /// The canvas hides the tiles of a PDF page's ink, and of its highlights, while there are none.
    func testFirstInkOnAPDFPageShowsAndComesBackWithRedo() {
        checkFirstStrokeOnPDF("toolPen")
    }

    func testFirstHighlightOnAPDFPageShowsAndComesBackWithRedo() {
        checkFirstStrokeOnPDF("toolHighlighter")
    }

    private func checkFirstStrokeOnPDF(_ tool: String) {
        let app = launchApp(Seed.demoNoPages + ["-MarginTestPDFPages", "1"], canvasTimeout: nil)
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 10))
        importTestPDF(app)
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 20))
        XCTAssertTrue(waitCount(0, canvas), "the PDF, not the demo notebook")
        waitStill(canvas)
        if !app.buttons[tool].isSelected { app.buttons[tool].tap() }
        XCTAssertTrue(wait("isSelected == true", app.buttons[tool]))
        XCTAssertTrue(waitForStroke(false, app, canvas), "nothing drawn yet")

        canvas.drag(from: (0.25, 0.45), to: (0.6, 0.45))
        XCTAssertTrue(waitCount(1, canvas), "\(canvas.value ?? "")")
        // The finished stroke is held above the tiles for up to a second: until then it would hide tiles that never drew.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let drawn = waitForStroke(true, app, canvas)
        shot("\(tool) on a PDF page", app)
        XCTAssertTrue(drawn, "the first stroke stays on the page")

        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(0, canvas))
        XCTAssertTrue(waitForStroke(false, app, canvas), "gone after Undo")
        app.buttons["redoButton"].tap()
        XCTAssertTrue(waitCount(1, canvas))
        XCTAssertTrue(waitForStroke(true, app, canvas), "back after Redo")
    }

    /// Waits until two screenshots in a row show a stroke (or none) where `checkFirstStrokeOnPDF` draws. That part of
    /// the fixture's page is plain white.
    private func waitForStroke(_ expected: Bool, _ app: XCUIApplication, _ canvas: XCUIElement, timeout: TimeInterval = 15) -> Bool {
        var right = 0
        var history: [String] = []
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if let columns = strokeColumns(app, canvas) {
                history.append(String(format: "%.1f s: %.2f", Date().timeIntervalSince(start), columns))
                right = (expected ? columns > 0.95 : columns == 0) ? right + 1 : 0
                if right >= 2 { return true }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        add(XCTAttachment(string: "expected a stroke: \(expected); columns with colour:\n" + history.joined(separator: "\n")))
        return false
    }

    /// How much of the stroke's length shows colour, 0 to 1. nil: no screenshot, or the page has no frame just now.
    private func strokeColumns(_ app: XCUIApplication, _ canvas: XCUIElement) -> Double? {
        let page = canvas.frame, window = app.windows.firstMatch.frame
        guard !page.isEmpty, !window.isEmpty, let image = app.screenshot().image.cgImage else { return nil }
        let scale = CGFloat(image.width) / window.width
        // Inside the ends of the stroke, and a little above and below it.
        let part = CGRect(x: page.minX + page.width * 0.28, y: page.minY + page.height * 0.45 - 20, width: page.width * 0.29, height: 40)
        let crop = CGRect(x: part.minX * scale, y: part.minY * scale, width: part.width * scale, height: part.height * scale).integral
        guard window.contains(part), let strip = image.cropping(to: crop) else { return nil }
        let width = strip.width, height = strip.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
        let coloured = (0..<width).filter { x in
            (0..<height).contains { y in
                let i = (y * width + x) * 4
                return min(pixels[i], pixels[i + 1], pixels[i + 2]) < 225
            }
        }
        return Double(coloured.count) / Double(width)
    }

    /// Waits until every part of the visible page shows ruled lines in `stable` screenshots in a row, so a page that
    /// blanks a moment after it first draws still fails. A missing tile is plain paper white. False after `timeout`.
    private func waitForInk(_ app: XCUIApplication, _ canvas: XCUIElement, stable: Int = 2, timeout: TimeInterval = 15) -> Bool {
        var clean = 0
        var blank: [String] = ["the page never resolved"]
        var history: [String] = []
        let start = Date()
        // Not an XCTWaiter: when its time is up it cuts off a screenshot, and the test fails with that error instead.
        while Date().timeIntervalSince(start) < timeout {
            // nil: the accessibility snapshot didn't resolve the page this time; neither a pass nor a fail.
            if let cells = blankCells(app, canvas) {
                blank = cells
                clean = blank.isEmpty ? clean + 1 : 0
                history.append(String(format: "%.1f s: %d blank", Date().timeIntervalSince(start), cells.count))
                if clean >= stable { return true }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        add(XCTAttachment(string: "blank cells (column,row): \(blank); \(lastCrop)\n" + history.joined(separator: "\n")))
        return false
    }

    private var lastCrop = ""
    /// The cells of a 5 x 5 grid over the visible ruled page that are almost all white. Visible means inside the
    /// window, below the find bar and the page's unruled top margin (~15 %), in a band above the keyboard.
    private func blankCells(_ app: XCUIApplication, _ canvas: XCUIElement) -> [String]? {
        // Taken twice, on purpose. While a text cursor blinks, Core Animation drops the ink tiles it hasn't needed for a
        // second or two. The screen still shows them, but a screenshot composes everything again, finds no tiles, and
        // asks for them: the first one is blank, the next one shows what the user sees (filmed on 22 Dec: the screen
        // stays drawn while the bar is open). So this test can't see the real blink of under 0.1 s when the bar
        // closes: docs/backlog.md, "UI follow-ups".
        _ = app.screenshot()
        let screen = app.screenshot()
        guard let image = screen.image.cgImage else { return ["no screenshot"] }
        let window = app.windows.firstMatch.frame
        let page = canvas.frame
        guard !page.isEmpty, !window.isEmpty else { return nil }
        let onScreen = page.intersection(window)
        guard !onScreen.isNull else { return ["page not on screen"] }
        var top = max(onScreen.minY, page.minY + page.height * 0.15)
        var bottom = onScreen.maxY
        let bar = app.otherElements["findBar"]
        // Only frames that look like a bar or a keyboard: a container reporting the whole pane must not empty the crop.
        if bar.exists, bar.frame.height < 120, bar.frame.maxY < bottom { top = max(top, bar.frame.maxY) }
        // A 360 pt band under the bar: a blank page shows in the band too, and it stays clear
        // of the keyboard on the 13" iPad (the keyboard's reported frame was unreliable while it animated in).
        bottom = min(bottom, top + 360)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, keyboard.frame.height < window.height * 0.6, keyboard.frame.minY > top + 150 { bottom = min(bottom, keyboard.frame.minY) }
        // Keep off the page edges.
        let visible = CGRect(x: onScreen.minX, y: top, width: onScreen.width, height: bottom - top).insetBy(dx: 8, dy: 8)
        guard !visible.isNull, visible.width > 100, visible.height > 100 else {
            return ["page not on screen: page \(page), bar \(bar.exists ? bar.frame : .null), keyboard \(keyboard.exists ? keyboard.frame : .null), top \(top), bottom \(bottom)"]
        }
        lastCrop = "page \(page), window \(window), bar \(bar.exists ? bar.frame : .null), keyboard \(keyboard.exists ? keyboard.frame : .null), visible \(visible), image \(image.width)x\(image.height)"
        let scale = CGFloat(image.width) / window.width
        let crop = CGRect(x: visible.minX * scale, y: visible.minY * scale, width: visible.width * scale, height: visible.height * scale).integral
        guard let part = image.cropping(to: crop) else { return ["crop failed"] }
        let width = part.width, height = part.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return ["no context"] }
        context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
        let grid = 5
        var inked = [Int](repeating: 0, count: grid * grid)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                if min(pixels[i], pixels[i + 1], pixels[i + 2]) < 225 { inked[(y * grid / height) * grid + x * grid / width] += 1 }
            }
        }
        let cellArea = Double(width * height) / Double(grid * grid)
        // A ruled line every ~32 pt crosses each cell several times: about 2-4 % of its pixels.
        return inked.indices.filter { Double(inked[$0]) / cellArea < 0.003 }.map { "\($0 % grid),\($0 / grid)" }
    }
}
