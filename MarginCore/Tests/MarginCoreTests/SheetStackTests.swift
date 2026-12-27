import Foundation
import Testing
@testable import MarginCore

/// Where an error is shown (THE-63).
struct SheetStackTests {
    private let export = UUID(), share = UUID()

    /// The window and both sheets: how many of them show the error.
    private func places(_ stack: SheetStack) -> Int {
        [nil, export, share].filter { stack.showsErrors(on: $0) }.count
    }

    @Test func anErrorShowsInExactlyOnePlaceWhateverIsOpen() {
        var stack = SheetStack()
        #expect(stack.isEmpty && stack.showsErrors(on: nil) && places(stack) == 1)
        stack.opened(export)
        #expect(!stack.isEmpty && stack.showsErrors(on: export) && places(stack) == 1)
        stack.opened(share)
        #expect(stack.showsErrors(on: share) && places(stack) == 1)
    }

    @Test func anUnconfirmedErrorMovesToWhatIsUnderTheClosedSheet() {
        var stack = SheetStack()
        stack.opened(export)
        stack.opened(share)
        stack.closed(share)
        #expect(stack.showsErrors(on: export) && places(stack) == 1)
        stack.closed(export)
        #expect(stack.isEmpty && stack.showsErrors(on: nil) && places(stack) == 1)
    }

    /// One panel replacing another can report the new one before the old one is gone.
    @Test func sheetsMayCloseOutOfOrderAndReportTwice() {
        var stack = SheetStack()
        stack.opened(export)
        stack.opened(share)
        stack.opened(share)
        stack.closed(export)
        stack.closed(export)
        #expect(stack.showsErrors(on: share))
        stack.closed(share)
        #expect(stack.isEmpty)
    }

    @Test func theSameErrorIsSaidOnceAndDifferentOnesTogether() {
        #expect(SheetStack.errorText([nil, nil]) == nil)
        #expect(SheetStack.errorText(["Disk full", "Disk full", nil]) == "Disk full")
        #expect(SheetStack.errorText(["Disk full", nil, "Page damaged"]) == "Disk full\n\nPage damaged")
    }
}
