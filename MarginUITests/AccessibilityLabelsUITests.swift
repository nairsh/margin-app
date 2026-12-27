import XCTest

/// What VoiceOver reads: key controls carry their command names, and the page canvas speaks its content (handwriting,
/// typed text, a PDF page) instead of the debug summary UI tests read. Data: `Seed.ai()` plus the flashcard seed.
@MainActor
final class AccessibilityLabelsUITests: XCTestCase {
    func testKeyControlsHaveAccessibilityLabels() {
        let app = launchApp(Seed.ai() + ["-MarginAudioCardsFixture", "YES", "-MarginFakeRecorder", "YES"])
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.label.hasPrefix("Page 1 of "), "canvas label: \(canvas.label)")
        // Version History left the default toolbar with the 7-tool layout (N9); it stays in the "…" menu.
        for label in ["Home", "Undo", "Pen", "Highlighter", "Eraser", "Lasso", "More options"] {
            XCTAssertTrue(app.button(where: "label == %@", label).appears(timeout: 5), "editor button labelled \(label)")
        }
        tapHome(app)
        for label in ["New", "Settings"] {
            XCTAssertTrue(app.button(where: "label == %@", label).appears(timeout: 8), "library button labelled \(label)")
        }
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.exists)
        XCTAssertTrue(tile.label.contains("Welcome to Margin"), "tile label: \(tile.label)")
    }

    /// Real users hear what is on the page, not the debug string UI tests read.
    func testCanvasValueIsSpokenWords() {
        let app = launchApp(Seed.ai() + ["-MarginAudioCardsFixture", "YES", "-MarginFakeRecorder", "YES", "-MarginSpokenValues", "YES"])
        let value = app.pageCanvas.value as? String ?? ""
        XCTAssertFalse(value.contains("paper="), value)
        XCTAssertTrue(value.hasPrefix("Handwriting"), value)
        XCTAssertTrue(value.contains("A little room for big ideas"), value)
    }

    /// An imported PDF page without ink is read as a PDF page, not as an empty page.
    func testPDFPageIsNotReadAsEmpty() {
        let app = launchApp(Seed.demoNoPages + ["-MarginTestPDFPages", "3", "-MarginForcePencilOnly", "YES", "-MarginSpokenValues", "YES"],
                            canvasTimeout: nil)
        importTestPDF(app)
        app.buttons["importShowInLibrary"].waitAndTap(timeout: 15)
        app.buttons["notebookTile_Orchard"].waitAndTap(timeout: 15)
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 10))
        XCTAssertTrue(wait("value BEGINSWITH 'PDF page'", canvas), "canvas value: \(canvas.value ?? "")")
    }
}
