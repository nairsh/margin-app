import Foundation

/// Decides whether a library change needs a new indexing pass. The app asks on every change, and a new pass cancels
/// the one before it, so changes that don't touch a notebook's content (opened, tagged) must not start one.
public struct IndexingGate: Sendable {
    private enum State { case idle, running, succeeded, failed }
    private struct Signature: Equatable {
        var modifiedAt: Date
        var title: String
        var pageCount: Int
    }
    private var state = State.idle
    private var signatures: [UUID: Signature] = [:]

    public init() {}

    /// True when a pass should start now; it then counts as running. After a failed pass every request starts one:
    /// a passing problem (file busy, disk full) would otherwise keep search off until a notebook changes. A running
    /// retry isn't restarted, so repeated requests make at most one at a time.
    public mutating func startPass(for notebooks: [NotebookSummary], immediately: Bool = false) -> Bool {
        var next: [UUID: Signature] = [:]
        next.reserveCapacity(notebooks.count)
        for s in notebooks { next[s.id] = Signature(modifiedAt: s.modifiedAt, title: s.title, pageCount: s.pageCount) }
        if !immediately, state == .running || state == .succeeded, next == signatures { return false }
        signatures = next
        state = .running
        return true
    }

    /// Call when the latest pass ends, not for one that a newer pass replaced.
    public mutating func passEnded(failed: Bool) { state = failed ? .failed : .succeeded }
}
