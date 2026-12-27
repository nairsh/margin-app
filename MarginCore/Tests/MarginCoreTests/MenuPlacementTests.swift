import CoreGraphics
import Testing
@testable import MarginCore

// The lasso EditMenu's placement (MenuPlacement.swift).
@Suite struct MenuPlacementTests {
    private let menu = CGSize(width: 340, height: 44)
    private let page = CGRect(x: 0, y: 0, width: 800, height: 1000)

    @Test func goesAboveWithAGapWhenThereIsRoom() {
        let placed = MenuPlacement.place(menu: menu, selection: CGRect(x: 300, y: 300, width: 200, height: 100), visible: page)
        #expect(placed.edge == .above)
        #expect(placed.origin == CGPoint(x: 230, y: 248))
    }

    @Test func flipsBelowNearTheTop() {
        let placed = MenuPlacement.place(menu: menu, selection: CGRect(x: 300, y: 20, width: 200, height: 100), visible: page)
        #expect(placed.edge == .below)
        #expect(placed.origin.y == 128)
    }

    @Test func nearFullPageSelectionStaysInsideTheVisibleCanvas() {
        let placed = MenuPlacement.place(menu: menu, selection: CGRect(x: 5, y: 10, width: 790, height: 985), visible: page)
        #expect(placed.edge == .inside)
        #expect(placed.origin.y >= page.minY && placed.origin.y + menu.height <= page.maxY)
    }

    @Test func clampsHorizontallyAtSmallZoom() {
        // A 300-pt-wide page (small zoom) with the selection at its right edge.
        let small = CGRect(x: 0, y: 0, width: 300, height: 400)
        let placed = MenuPlacement.place(menu: menu, selection: CGRect(x: 250, y: 200, width: 40, height: 40), visible: small)
        // Wider than the view: left-aligned at the inset, not pushed off either side further than it must be.
        #expect(placed.origin.x == 4)
        let wide = CGRect(x: 0, y: 0, width: 500, height: 400)
        let right = MenuPlacement.place(menu: menu, selection: CGRect(x: 450, y: 200, width: 40, height: 40), visible: wide)
        #expect(right.origin.x + menu.width <= wide.maxX - 4)
    }

    @Test func usesTheVisiblePartOfAScrolledPage() {
        // Only y 500...900 of the page is on screen; the selection's top is scrolled away.
        let visible = CGRect(x: 0, y: 500, width: 800, height: 400)
        let placed = MenuPlacement.place(menu: menu, selection: CGRect(x: 100, y: 200, width: 400, height: 600), visible: visible)
        #expect(placed.origin.y >= 504 && placed.origin.y + menu.height <= 896)
    }
}
