import Foundation
import Synchronization
import Testing
@testable import MarginCore

private final class Closes: Sendable {
    let list = Mutex<[Bool]>([])
    var all: [Bool] { list.withLock { $0 } }
    func interval() -> Signposts.Interval { .init { [self] finished in list.withLock { $0.append(finished) } } }
}

@Test func anIntervalEndsOnceWhateverComesAfter() {
    let closes = Closes()
    do {
        let interval = closes.interval()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in interval.end() }   // several tiles land at once
        interval.cancel()
    }
    #expect(closes.all == [true])
}

@Test func anIntervalThatNeverEndedClosesAsUnfinished() {
    struct Failed: Error {}
    let closes = Closes()
    func work(fails: Bool) throws {
        let interval = closes.interval()
        if fails { throw Failed() }
        interval.end()
    }
    #expect(throws: Failed.self) { try work(fails: true) }
    #expect(closes.all == [false])
    let cancelled = closes.interval()
    cancelled.cancel()
    cancelled.end()
    #expect(closes.all == [false, false])
}
