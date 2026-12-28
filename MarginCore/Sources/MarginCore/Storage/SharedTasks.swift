import Foundation

/// Runs slow work once for everyone who asks for the same thing, and stops it when nobody waits any more. A fast scroll
/// asks for hundreds of covers and wants the last few: without the stop, those wait behind all the others.
public actor SharedTasks<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let id: Int
        let task: Task<Value, any Error>
        var waiting = 1
    }
    private var running: [Key: Entry] = [:]
    private var started = 0

    public init() {}

    /// The value of the work already running for `key`, or of `work`, which starts now on another thread. `work` should
    /// check for cancellation before each slow step.
    public func value(for key: Key, priority: TaskPriority = .utility, _ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let entry: Entry
        if let known = running[key] {
            entry = known
            running[key]?.waiting += 1
        } else {
            started += 1
            entry = Entry(id: started, task: Task.detached(priority: priority) {
                try Task.checkCancellation()
                return try work()
            })
            running[key] = entry
        }
        defer { if running[key]?.id == entry.id { running[key] = nil } }
        return try await withTaskCancellationHandler {
            try await entry.task.value
        } onCancel: {
            Task { await self.stopWaiting(for: key, entry.id) }
        }
    }

    private func stopWaiting(for key: Key, _ id: Int) {
        guard let entry = running[key], entry.id == id else { return }
        guard entry.waiting == 1 else { running[key]?.waiting -= 1; return }
        // Asked for again, it starts anew.
        running[key] = nil
        entry.task.cancel()
    }
}
