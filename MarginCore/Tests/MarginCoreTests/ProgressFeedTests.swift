import MarginCore
import Testing

@MainActor struct ProgressFeedTests {
    private struct Stop: Error {}

    @Test func stepsArriveInOrderAndTheLastIsShownBeforeItReturns() async {
        var shown: [Int] = []
        let result = await withProgress({ done, _ in shown.append(done) }) { progress in
            await Task.detached { for i in 1...5_000 { progress(i, 5_000) } }.value
            return "done"
        }
        #expect(result == "done")
        #expect(shown.last == 5_000)
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// A step is shown while the job still runs, not only at the end.
    @Test(.timeLimit(.minutes(1))) func aStepIsShownWhileTheJobWaits() async {
        let (seen, sawIt) = AsyncStream.makeStream(of: Void.self)
        await withProgress({ _, _ in sawIt.yield() }) { progress in
            progress(1, 2)
            for await _ in seen { break }
        }
    }

    @Test func aFailureStillShowsTheLastStep() async {
        var shown: [Int] = []
        await #expect(throws: Stop.self) {
            try await withProgress({ done, _ in shown.append(done) }) { progress in
                progress(3, 9)
                throw Stop()
            }
        }
        #expect(shown == [3])
    }
}
