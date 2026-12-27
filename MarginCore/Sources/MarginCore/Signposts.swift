import Foundation
import os
import Synchronization

/// Timing intervals for Instruments, in release builds too. Names and how to record: docs/benchmarks.md.
/// Privacy: names are fixed text. Never pass a title, a file name or note text.
public enum Signposts {
    /// `dynamicTracing` is off unless a tool such as Instruments records.
    private static let signposter = OSSignposter(subsystem: "Margin", category: .dynamicTracing)

    /// Starts an interval. nil while nobody records, so a call then costs one check.
    /// Each interval has its own id: intervals of one name may overlap, and may end on another thread.
    public static func begin(_ name: StaticString) -> Interval? {
        let signposter = signposter
        guard signposter.isEnabled else { return nil }
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        return Interval { finished in
            if finished { signposter.endInterval(name, state) } else { signposter.endInterval(name, state, "unfinished") }
        }
    }

    /// Ends exactly once (a second end is a crash in debug builds). One that is let go without `end()`, after an
    /// error for example, closes as "unfinished", so its time isn't mistaken for a real one.
    public final class Interval: Sendable {
        private let close: Mutex<(@Sendable (_ finished: Bool) -> Void)?>

        init(_ close: @escaping @Sendable (_ finished: Bool) -> Void) { self.close = Mutex(close) }
        deinit { take()?(false) }

        public func end() { take()?(true) }
        public func cancel() { take()?(false) }

        private func take() -> (@Sendable (Bool) -> Void)? {
            close.withLock { close in
                defer { close = nil }
                return close
            }
        }
    }
}
