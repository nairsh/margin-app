import Foundation

/// Runs a long job and shows its progress on the main actor, in order. The job may report from any thread and as often
/// as it likes: when the screen is busy, only the newest step waits. The last step is shown before this returns.
@MainActor
public func withProgress<T: Sendable>(
    _ show: @escaping @MainActor (_ done: Int, _ total: Int) -> Void,
    _ job: @MainActor (_ progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async throws -> T
) async rethrows -> T {
    let (steps, feed) = AsyncStream.makeStream(of: (done: Int, total: Int).self, bufferingPolicy: .bufferingNewest(1))
    let shown = Task { @MainActor in for await step in steps { show(step.done, step.total) } }
    do {
        let result = try await job { feed.yield((done: $0, total: $1)) }
        feed.finish()
        await shown.value
        return result
    } catch {
        feed.finish()
        await shown.value
        throw error
    }
}
