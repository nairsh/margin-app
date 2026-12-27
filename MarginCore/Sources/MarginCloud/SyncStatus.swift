/// What the UI shows for the library or one notebook.
public enum SyncStatus: Equatable, Sendable {
    case synced, syncing, offline, error(Reason), off

    public enum Reason: Equatable, Sendable {
        /// iCloud is full. Sends wait for the backoff, local work is safe.
        case quotaExceeded
        /// A different iCloud account signed in. Sync stopped until the app calls `SyncCoordinator.adoptCurrentAccount()`.
        case accountChanged
        /// Anything else, with CloudKit's description, for a support screen.
        case other(String)
    }

    /// The one rule behind every status. `outstanding` is the number of local changes not yet acknowledged.
    public static func compute(isOn: Bool, outstanding: Int, offline: Bool, error: Reason?) -> SyncStatus {
        guard isOn else { return .off }
        if let error { return .error(error) }
        if offline { return .offline }
        return outstanding > 0 ? .syncing : .synced
    }
}
