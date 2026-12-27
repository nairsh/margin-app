import Foundation
import Testing
@testable import MarginCore

struct FocusDockTests {
    private let container = CGSize(width: 1000, height: 800)
    private let horizontalBar = CGSize(width: 550, height: 54)
    private let verticalBar = CGSize(width: 54, height: 587)
    private let minimisedBar = CGSize(width: 98, height: 54)

    @Test func snapPicksTheNearestEdge() {
        #expect(FocusDock.snap(center: CGPoint(x: 40, y: 400), container: container, previous: .horizontal) == .leading)
        #expect(FocusDock.snap(center: CGPoint(x: 960, y: 400), container: container, previous: .leading) == .trailing)
        #expect(FocusDock.snap(center: CGPoint(x: 500, y: 30), container: container, previous: .trailing) == .horizontal)
    }

    @Test func snapKeepsThePreviousDockInTheMiddleAndAtTheBottom() {
        // The centre of the page is further than the threshold from every dockable edge.
        #expect(FocusDock.snap(center: CGPoint(x: 500, y: 400), container: container, previous: .leading) == .leading)
        // The bottom edge has no dock (the page pill and writing live there): a drag that
        // ends low in the middle keeps its dock instead of jumping to the top.
        #expect(FocusDock.snap(center: CGPoint(x: 500, y: 760), container: container, previous: .trailing) == .trailing)
    }

    @Test func snapThresholdIsInclusive() {
        let at = FocusDock.snapThreshold
        #expect(FocusDock.snap(center: CGPoint(x: at, y: 400), container: container, previous: .trailing) == .leading)
        #expect(FocusDock.snap(center: CGPoint(x: at + 1, y: 400), container: container, previous: .trailing) == .trailing)
    }

    @Test func draggingAMinimisedToolbarOutExpandsToTheEdgeOrTop() {
        #expect(FocusDock.snap(center: CGPoint(x: 950, y: 400), container: container, previous: .minimised) == .trailing)
        #expect(FocusDock.snap(center: CGPoint(x: 500, y: 400), container: container, previous: .minimised) == .horizontal)
    }

    @Test func originsPutEachDockOnItsEdge() {
        let inset = FocusDock.edgeInset
        let leading = FocusDock.leading.origin(container: container, toolbarSize: verticalBar, expandedDock: .leading)
        #expect(Double(leading.x) == inset)
        #expect(Double(leading.y) == 106.5)
        let trailing = FocusDock.trailing.origin(container: container, toolbarSize: verticalBar, expandedDock: .trailing)
        #expect(Double(trailing.x) == 1000 - 54 - inset)
        let top = FocusDock.horizontal.origin(container: container, toolbarSize: horizontalBar, expandedDock: .leading)
        #expect(Double(top.x) == Double((1000 - 550) / 2))
        #expect(Double(top.y) == inset)
    }

    @Test func minimisedStaysOnItsExpandedEdge() {
        var state = FocusToolbarState(dock: .trailing)
        state.minimise()
        let origin = state.origin(container: container, toolbarSize: minimisedBar)
        #expect(Double(origin.x) == 1000 - 98 - FocusDock.edgeInset)
        #expect(Double(origin.y) == Double((800 - 54) / 2))
        state.expand()
        #expect(state.dock == .trailing)
    }

    @Test func dockToAnEdgeAlsoExpandsAndMinimisedIsNeverAnExpandedDock() {
        var state = FocusToolbarState(dock: .minimised, expandedDock: .leading)
        state.dock(to: .trailing)
        #expect(state.dock == .trailing && state.expandedDock == .trailing)
        state.minimise()
        #expect(state.dock == .minimised && state.expandedDock == .trailing)
        #expect(FocusToolbarState(dock: .horizontal, expandedDock: .minimised).expandedDock == .horizontal)
    }

    @Test func savedStateRoundTripsAndUnknownValuesFallBack() {
        let saved = FocusToolbarState(dock: .minimised, expandedDock: .leading)
        #expect(FocusToolbarState(rawDock: saved.dock.rawValue, rawExpandedDock: saved.expandedDock.rawValue) == saved)
        #expect(FocusToolbarState(rawDock: "futureDock", rawExpandedDock: nil) == FocusToolbarState())
        #expect(FocusToolbarState(rawDock: nil, rawExpandedDock: nil) == FocusToolbarState())
        // A minimised toolbar saved without its expanded dock restarts at the top.
        #expect(FocusToolbarState(rawDock: "minimised", rawExpandedDock: nil)?.expandedDock == .horizontal)
    }

    @Test func originClampsIntoATooSmallContainer() {
        let origin = FocusDock.leading.origin(container: CGSize(width: 320, height: 200), toolbarSize: verticalBar, expandedDock: .leading)
        #expect(origin.x >= 0 && origin.y == 0)
    }
}
