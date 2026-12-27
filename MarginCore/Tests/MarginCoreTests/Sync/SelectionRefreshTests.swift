import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// The lasso selection holds copies of the elements it was drawn around (THE-30).
@MainActor struct SelectionRefreshTests {
    private func color(_ element: CanvasElement?) -> ColorRGBA? {
        if case .stroke(let stroke) = element { stroke.color } else { nil }
    }

    @Test func movingASelectionKeepsWhatAnotherDeviceChangedMeanwhile() throws {
        let (sa, a, sb, b, page) = try twoDevices()
        let strokes = [inkStroke(0), inkStroke(50), inkStroke(100)]
        try a.apply(.add(strokes), to: page)
        try push(sa, a, into: sb, b)
        // B lassoes all three. A recolours the first and erases the second.
        let selection = try b.content(for: page).elements
        try a.apply(.update([inkStroke(0, id: strokes[0].id, color: .inkRed)]), to: page)
        try a.apply(.remove([strokes[1].id]), to: page)
        try push(sa, a, into: sb, b)

        let now = b.current(selection, on: page)
        #expect(now.map(\.id) == [strokes[0].id, strokes[2].id])
        #expect(color(now.first) == .inkRed)
        try b.apply(.update(PageEditing.translate(now, dx: 10, dy: 0)), to: page)
        let after = try b.content(for: page).elements
        #expect(after.map(\.id) == [strokes[0].id, strokes[2].id])
        #expect(color(after.first) == .inkRed, "the move must not bring the old colour back")
    }

    @Test func undoAndPageDeletionLeaveNothingStaleSelected() throws {
        let store = try freshStore()
        let (document, page) = try store.newNotebook()
        let first = inkStroke(0), second = inkStroke(50)
        try document.apply(.add([first]), to: page)
        try document.apply(.add([second]), to: page)
        let moved = PageEditing.translate([second, first], dx: 10, dy: 0)
        try document.apply(.update(moved), to: page)
        #expect(document.current([second, first], on: page) == moved, "in the selection's own order")
        try document.undo()
        #expect(document.current(moved, on: page) == [second, first], "back where it was")
        try document.undo()
        #expect(document.current(moved, on: page) == [first], "the second stroke isn't there any more")

        _ = try document.addPage()
        try document.removePage(page)
        #expect(document.current([first], on: page).isEmpty)
    }
}
