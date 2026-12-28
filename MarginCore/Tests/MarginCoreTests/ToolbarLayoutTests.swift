import Testing
@testable import MarginCore

/// V3.5 phase 5 (N9 Customize toolbar): the saved toolbar layout — order, visibility, reset, and safe decoding of
/// old or unknown data.
@Suite struct ToolbarLayoutTests {
    private func expect(_ value: Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(value, comment, sourceLocation: sourceLocation)
    }

    @Test func defaultLayoutShowsTheFigmaToolsInOrder() {
        let layout = ToolbarLayout()
        #expect(layout.shown == [.pen, .highlighter, .eraser, .lasso, .shapes, .text, .image])
        #expect(layout.stored == ToolbarLayout.defaultValue)
        #expect(ToolbarLayout(ToolbarLayout.defaultValue) == ToolbarLayout())
        // Coming-soon items are never shown, whatever the stored string says.
        let forced = ToolbarLayout("+pen,+ruler,+selectText")
        #expect(!forced.shown.contains(.ruler))
        #expect(!forced.shown.contains(.selectText))
    }

    @Test func previouslySavedToolbarSurvivesTheNewDefault() {
        let saved = "+highlighter,+pen,+eraser,+lasso,+shapes,+text,+image,+audio,-recordings,+shapesSnap,+versionHistory,-addPage,+search,-pencil,-sticky,-laser,-selectText,-ruler,-zoomWindow"
        let layout = ToolbarLayout(saved)
        #expect(layout.stored == saved)
        #expect(layout.shown == [.highlighter, .pen, .eraser, .lasso, .shapes, .text, .image, .audio, .shapesSnap, .versionHistory, .search])
        #expect(layout.showsPenPresets)
    }

    @Test func penPresetVisibilityPersistsAndResetShowsPresets() {
        var layout = ToolbarLayout()
        layout.showsPenPresets = false
        #expect(ToolbarLayout(layout.stored) == layout)
        layout = ToolbarLayout()
        #expect(layout.showsPenPresets)
    }

    @Test func persistenceRoundTripKeepsOrderAndVisibility() {
        var layout = ToolbarLayout()
        expect(layout.setEnabled(.text, false))
        expect(layout.setEnabled(.sticky, true))
        // Hide Highlighter too so Pen's next shown neighbour is Eraser (Highlighter must stay: last-shown guard).
        expect(layout.move(.eraser, to: 1))
        expect(layout.swapInRow(.pen, by: 1))
        #expect(Array(layout.shown.prefix(3)) == [.eraser, .pen, .highlighter])
        let restored = ToolbarLayout(layout.stored)
        #expect(restored == layout)
        #expect(restored.stored == layout.stored)
        #expect(Array(restored.shown.prefix(3)) == [.eraser, .pen, .highlighter])
        #expect(!restored.shown.contains(.text))
        #expect(restored.shown.contains(.sticky))
        #expect(Array(restored.order.prefix(3)) == [.eraser, .pen, .highlighter])
    }

    @Test func unknownAndDuplicateNamesAreSkippedAndNewItemsJoinInDefaultState() {
        // "+futureTool" and "+madeUp" are names from another build: skipped, never shown. A repeated item keeps its
        // first placement and first setting; "+ruler" (coming soon) is never enabled.
        let stored = "+futureTool,-pen,+highlighter,-eraser,+pen,-sticky,+madeUp,+laser,+ruler,+eraser,++pen,-"
        let legacy = ToolbarLayout(stored)
        #expect(Array(legacy.order.prefix(4)) == [.pen, .highlighter, .eraser, .sticky])
        #expect(!legacy.isEnabled(.pen))
        #expect(legacy.isEnabled(.highlighter))
        #expect(!legacy.isEnabled(.eraser))
        #expect(!legacy.isEnabled(.sticky))
        #expect(legacy.isEnabled(.laser))
        #expect(!legacy.isEnabled(.ruler))
        #expect(!legacy.shown.contains { !ToolbarItem.available($0) })
        #expect(Set(legacy.order) == Set(ToolbarItem.defaultOrder))
        #expect(legacy.order.count == ToolbarItem.defaultOrder.count)
        // Items the string didn't mention join at the end, on when they are on by default.
        let partial = ToolbarLayout("-pen")
        #expect(partial.order.first == .pen)
        #expect(partial.order.suffix(3) == [.selectText, .ruler, .zoomWindow])
        #expect(!partial.isEnabled(.pen))
        #expect(partial.isEnabled(.lasso) && partial.isEnabled(.image))
        #expect(!partial.isEnabled(.sticky))
        // Junk or empty data is the default layout.
        #expect(ToolbarLayout("").stored == ToolbarLayout().stored)
        #expect(ToolbarLayout("nonsense,,,").stored == ToolbarLayout().stored)
        #expect(ToolbarLayout("+futureTool").stored == ToolbarLayout().stored)
    }

    @Test func lastShownItemStays() {
        var layout = ToolbarLayout()
        for item in layout.shown.dropLast() { expect(layout.setEnabled(item, false)) }
        #expect(layout.shown == [.image])
        expect(!layout.setEnabled(.image, false), "the toolbar keeps at least one item")
        #expect(layout.shown == [.image])
        // Turning on again works; turning on a shown item or a coming-soon item is a no-op.
        expect(!layout.setEnabled(.image, true))
        expect(!layout.setEnabled(.ruler, true))
        expect(layout.setEnabled(.pen, true))
        #expect(layout.shown == [.pen, .image])
    }

    @Test func moveClamps() {
        var layout = ToolbarLayout()
        expect(!layout.move(.pen, to: 0), "already first")
        expect(layout.move(.pen, to: 999))
        #expect(layout.order.last == .pen)
        #expect(ToolbarLayout().order.last == .zoomWindow)
    }

    @Test func swapInRowMovesOneVisiblePlace() {
        var layout = ToolbarLayout()
        expect(!layout.swapInRow(.pen, by: -1), "nothing above Pen")
        expect(layout.swapInRow(.pen, by: 1))
        #expect(Array(layout.shown.prefix(2)) == [.highlighter, .pen])
        expect(!layout.swapInRow(.highlighter, by: -1), "Highlighter is first now")
        expect(layout.swapInRow(.pen, by: -1), "Pen swaps with Highlighter")
        #expect(Array(layout.shown.prefix(2)) == [.pen, .highlighter])
        expect(!layout.swapInRow(.image, by: 1), "nothing shown below Image")
        // A hidden item in between is passed over.
        expect(layout.setEnabled(.highlighter, false))
        expect(layout.swapInRow(.pen, by: 1))
        #expect(Array(layout.shown.prefix(2)) == [.eraser, .pen])
        // Hidden and coming-soon items have no place in the row.
        expect(!layout.swapInRow(.sticky, by: 1))
        expect(!layout.swapInRow(.ruler, by: -1))
    }

    @Test func moreToolsListsHiddenItemsInLayoutOrder() {
        var layout = ToolbarLayout()
        #expect(layout.moreTools.contains(.sticky) && layout.moreTools.contains(.laser) && layout.moreTools.contains(.selectText))
        #expect(!layout.moreTools.contains(.pen))
        #expect(layout.moreTools.contains(.addPage) && layout.moreTools.contains(.search))
        expect(layout.setEnabled(.sticky, true))
        #expect(!layout.moreTools.contains(.sticky))
        #expect(layout.shown.contains(.sticky))
    }

    @Test func defaultsAndComingSoonMatchTheFigmaSheet() {
        #expect(ToolbarItem.comingSoon == [.selectText, .ruler, .zoomWindow])
        #expect(ToolbarItem.defaultShown.allSatisfy(ToolbarItem.available))
        #expect(ToolbarItem.defaultShown.isDisjoint(with: ToolbarItem.customizeSuggestions))
        #expect(Set(ToolbarItem.defaultOrder) == Set(ToolbarItem.allCases))
    }

    @Test func aNarrowToolbarShowsThePensThatFitAndAlwaysTheOneInUse() {
        let pens = ["black", "blue", "red", "green"]
        func fitting(_ count: Int, _ used: String?) -> [String] { ToolbarLayout.fittingPens(pens, count: count) { $0 == used } }
        #expect(fitting(3, "blue") == ["black", "blue", "red"])
        #expect(fitting(3, "green") == ["black", "blue", "green"])
        #expect(fitting(3, nil) == ["black", "blue", "red"])
        #expect(fitting(9, "green") == pens)
        #expect(fitting(1, "black").isEmpty)
        #expect(fitting(-4, "black").isEmpty)
    }
}
