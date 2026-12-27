import MarginCore
import Testing

@Test func timeLeftIsGuessedFromThePartThatIsDone() {
    #expect(TimeLeft.text(fraction: 0.5, elapsed: .seconds(1)) == nil, "too early to say")
    #expect(TimeLeft.text(fraction: 0, elapsed: .seconds(60)) == nil && TimeLeft.text(fraction: 1, elapsed: .seconds(60)) == nil)
    #expect(TimeLeft.text(fraction: 0.5, elapsed: .seconds(30)) == "Less than 1 min left")
    #expect(TimeLeft.text(fraction: 0.25, elapsed: .seconds(30)) == "About 2 min left")
}
