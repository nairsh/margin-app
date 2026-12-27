import CoreGraphics
import Testing
@testable import MarginCore

/// Pull past the last page and hold to add one (THE-131).
struct PullToAddPageTests {
    @Test func pullAndHoldAddsExactlyOnePage() {
        var pull = PullToAddPage()
        pull.moved(past: 30, at: 0)
        #expect(pull.stage == .pulling)
        pull.moved(past: 80, at: 0.1)
        #expect(pull.stage == .holding)
        pull.moved(past: 80, at: 0.6)
        #expect(pull.stage == .ready)
        let first = pull.ended(), second = pull.ended()
        #expect(first && !second, "a second call for the same pull adds nothing")
        #expect(pull.stage == .none)
    }

    @Test func lettingGoEarlyAddsNothing() {
        var short = PullToAddPage()
        short.moved(past: 40, at: 0); short.moved(past: 40, at: 5)
        let tooShort = short.ended()
        #expect(!tooShort, "never far enough")
        var quick = PullToAddPage()
        quick.moved(past: 90, at: 0); quick.moved(past: 90, at: 0.2)
        let tooQuick = quick.ended()
        #expect(!tooQuick, "far, but not held")
    }

    @Test func scrollingBackCancelsAndStartsAfresh() {
        var pull = PullToAddPage()
        pull.moved(past: 80, at: 0); pull.moved(past: 80, at: 1)
        pull.moved(past: 20, at: 1.1)
        #expect(pull.stage == .pulling)
        pull.moved(past: 80, at: 1.2)
        #expect(pull.stage == .holding, "the hold counts from the second pull")
        pull.moved(past: 0, at: 1.3)
        #expect(pull.stage == .none)
    }

    @Test func aFingerThatRelaxesALittleStillHolds() {
        var pull = PullToAddPage()
        pull.moved(past: 66, at: 0); pull.moved(past: 52, at: 0.5)
        #expect(pull.stage == .ready)
    }
}
