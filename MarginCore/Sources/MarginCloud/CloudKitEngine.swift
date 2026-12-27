import CloudKit
import Foundation

/// The real engine: CKSyncEngine on the private database. Its delegate turns events into `CloudEvent`s.
/// Use it as the coordinator's factory:
/// `SyncCoordinator(store: store) { CloudKitEngine(container: CKContainer(identifier: id), state: $0, coordinator: $1) }`.
/// Needs the iCloud entitlement and a container (not set up yet: docs/backlog.md M4).
@MainActor public final class CloudKitEngine: CloudEngine {
    private let engine: CKSyncEngine
    /// CKSyncEngine holds its delegate weakly; this keeps it alive as long as the engine.
    private let delegate: Delegate

    public init(container: CKContainer, state: Data?, coordinator: SyncCoordinator) {
        delegate = Delegate(coordinator: coordinator)
        let serialization = state.flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        var config = CKSyncEngine.Configuration(database: container.privateCloudDatabase, stateSerialization: serialization,
                                                delegate: delegate)
        config.automaticallySync = true
        engine = CKSyncEngine(config)
        delegate.owner = self
    }

    public func addSaves(_ ids: [CKRecord.ID]) {
        guard !ids.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
    }

    public func removeSaves(_ ids: [CKRecord.ID]) {
        guard !ids.isEmpty else { return }
        engine.state.remove(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
    }

    public func addDeletes(_ ids: [CKRecord.ID]) {
        guard !ids.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
    }

    public func saveZone(_ zone: CKRecordZone) { engine.state.add(pendingDatabaseChanges: [.saveZone(zone)]) }

    public func fetchChanges() async throws { try await engine.fetchChanges() }

    public func sendChanges() async throws { try await engine.sendChanges() }

    public func cancel() {
        delegate.coordinator = nil
        let engine = engine
        Task { await engine.cancelOperations() }
    }
}

@MainActor private final class Delegate: CKSyncEngineDelegate {
    weak var coordinator: SyncCoordinator?
    /// Sent with every event, so the coordinator can ignore the late events of an engine it replaced.
    weak var owner: CloudKitEngine?

    init(coordinator: SyncCoordinator) { self.coordinator = coordinator }

    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await route(event)
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                               syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        var saves: [CKRecord.ID] = [], deletes: [CKRecord.ID] = []
        for change in syncEngine.state.pendingRecordZoneChanges where context.options.scope.contains(change) {
            switch change {
            case .saveRecord(let id): saves.append(id)
            case .deleteRecord(let id): deletes.append(id)
            @unknown default: break
            }
        }
        let (records, deleting) = await batch(saves, deletes)
        guard !records.isEmpty || !deleting.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: records, recordIDsToDelete: deleting)
    }

    private func batch(_ saves: [CKRecord.ID], _ deletes: [CKRecord.ID]) -> ([CKRecord], [CKRecord.ID]) {
        guard let c = coordinator, let owner else { return ([], []) }
        let records = c.nextBatch(saves, from: owner)
        return (records, records.count < SyncCoordinator.batchLimit ? c.nextDeletes(deletes, from: owner) : [])
    }

    private func route(_ event: CKSyncEngine.Event) async {
        guard let c = coordinator, let owner else { return }
        func emit(_ e: CloudEvent) async { await c.handle(e, from: owner) }
        switch event {
        case .stateUpdate(let update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) { await emit(.state(data)) }
        case .accountChange(let change):
            switch change.changeType {
            case .signIn(let user): await emit(.account(.signIn(user: user.recordName)))
            case .signOut(let user): await emit(.account(.signOut(user: user.recordName)))
            case .switchAccounts: await emit(.account(.switchAccounts))
            @unknown default: break
            }
        case .fetchedDatabaseChanges(let changes):
            // Any reason (deleted, purged, encryptedDataReset): the zone is made again and everything re-sent.
            if changes.deletions.contains(where: { $0.zoneID.zoneName == CloudRecords.zoneName }) { await emit(.zoneDeleted) }
        case .fetchedRecordZoneChanges(let changes):
            await emit(.fetched(changes.modifications.map(\.record)))
        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves { await emit(.zoneSaveFailed(failure.error)) }
        case .sentRecordZoneChanges(let sent):
            await emit(.sent(saved: sent.savedRecords, failed: sent.failedRecordSaves.map { (record: $0.record, error: $0.error) },
                                 deleted: sent.deletedRecordIDs, failedDeletes: sent.failedRecordDeletes.map { (id: $0.key, error: $0.value) }))
        case .didSendChanges:
            await emit(.didSend)
        case .didFetchRecordZoneChanges(let done):
            if done.zoneID.zoneName == CloudRecords.zoneName, let error = done.error { await emit(.zoneFetchFailed(error)) }
        case .didFetchChanges:
            await emit(.didFetch)
        case .willFetchChanges, .willFetchRecordZoneChanges, .willSendChanges:
            break
        @unknown default:
            break
        }
    }
}
