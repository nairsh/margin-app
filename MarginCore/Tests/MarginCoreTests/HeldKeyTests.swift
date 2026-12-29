import Testing
@testable import MarginCore

struct HeldKeyTests {
    private let start = ContinuousClock.now

    @Test func holdingTheKeyOpensOnce() {
        var key = HeldKeyToggle()
        var shown = key.press(shown: false, at: start)
        #expect(shown)
        // The first repeat after half a second, then ten a second for longer than the pause.
        for i in 0..<30 {
            shown = key.press(shown: shown, at: start + .milliseconds(530 + i * 100))
            #expect(shown, "repeat \(i)")
        }
        shown = key.press(shown: shown, at: start + .seconds(6))
        #expect(!shown, "a new press closes it")
    }

    @Test func holdingTheKeyClosesOnce() {
        var key = HeldKeyToggle()
        let opened = key.press(shown: false, at: start)
        let closed = key.press(shown: true, at: start + .seconds(5))
        let held = key.press(shown: false, at: start + .milliseconds(5530))
        #expect(opened && !closed && !held)
    }

    /// Opened, a document picked with Return, and opened again, all within the pause.
    @Test func aPressAfterItClosedAnotherWayCounts() {
        var key = HeldKeyToggle()
        let first = key.press(shown: false, at: start)
        let second = key.press(shown: false, at: start + .milliseconds(400))
        #expect(first && second)
    }
}
