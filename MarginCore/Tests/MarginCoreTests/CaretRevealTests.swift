import Foundation
import Testing
@testable import MarginCore

/// The line being typed stays above the keyboard.
struct CaretRevealTests {
    private let visible: ClosedRange<CGFloat> = 100...700, range: ClosedRange<CGFloat> = 0...2000

    @Test func aLineInViewLeavesThePagesAlone() {
        #expect(CaretReveal.scroll(caret: 400...420, visible: visible, offset: 300, range: range) == 0)
        #expect(CaretReveal.scroll(caret: 648...668, visible: visible, offset: 300, range: range) == 0)
    }

    @Test func aLineUnderTheKeyboardComesUpWithRoomToSpare() {
        #expect(CaretReveal.scroll(caret: 900...920, visible: visible, offset: 300, range: range) == 252)   // 920 + 32 - 700
        #expect(CaretReveal.scroll(caret: 655...675, visible: visible, offset: 300, range: range) == 7)
    }

    @Test func aLineAboveTheTopComesDown() {
        #expect(CaretReveal.scroll(caret: 40...60, visible: visible, offset: 300, range: range) == -92)
    }

    @Test func thePagesStopAtTheirEnds() {
        #expect(CaretReveal.scroll(caret: 900...920, visible: visible, offset: 1900, range: range) == 100)
        #expect(CaretReveal.scroll(caret: 40...60, visible: visible, offset: 50, range: range) == -50)
        #expect(CaretReveal.scroll(caret: 900...920, visible: visible, offset: 2050, range: range) == 0)
    }

    @Test func aTallLineShowsItsBottom() {
        #expect(CaretReveal.scroll(caret: 200...900, visible: visible, offset: 300, range: range) == 200)
    }
}
