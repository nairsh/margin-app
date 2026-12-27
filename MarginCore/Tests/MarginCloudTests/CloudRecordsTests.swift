import CloudKit
import Foundation
import Testing
@testable import MarginCloud
@testable import MarginCore

/// Every temp file of these tests is in this folder, which goes away when the process ends: no test has to clean up.
private let cloudRunFolder: URL = {
    let folder = FileManager.default.temporaryDirectory.appending(path: "MarginCloudTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: cloudRunFolder) }
    return folder
}()

/// A fresh temp path. Nothing is there yet.
func cloudTempDir() -> URL { cloudRunFolder.appending(path: UUID().uuidString, directoryHint: .isDirectory) }

@Test func anInlinePayloadRoundTrips() throws {
    let dir = cloudTempDir()
    let key = RecordKey.page(UUID(), UUID())
    let record = SyncRecord(key: key, schema: 2, payload: Data([1, 2, 3]))
    let spill = dir.appending(path: "spill")
    let ck = try CloudRecords.ckRecord(record, base: nil, spill: spill)
    #expect(ck.recordType == "page")
    #expect(ck.recordID.recordName == "\(key.zone)/page/\(key.name)")
    #expect(ck.recordID.zoneID.zoneName == "Margin")
    #expect(CloudRecords.key(ck.recordID) == key)
    #expect(try CloudRecords.syncRecord(ck) == record)
    #expect(!FileManager.default.fileExists(atPath: spill.path))
}

@Test func aLargePayloadGoesAsAnAssetAndBack() throws {
    let dir = cloudTempDir()
    let key = RecordKey.inkChunk(UUID(), page: UUID(), chunk: "c1")
    let record = SyncRecord(key: key, payload: Data(repeating: 7, count: 700_001))
    let spill = dir.appending(path: "spill")
    let ck = try CloudRecords.ckRecord(record, base: nil, spill: spill)
    let inline: Data? = ck["payload"], asset: CKAsset? = ck["payloadAsset"]
    #expect(inline == nil && asset?.fileURL?.path == spill.path)
    #expect(try CloudRecords.syncRecord(ck) == record)

    // Small again: the asset field is cleared, so a reader never sees both.
    let small = SyncRecord(key: key, payload: Data([9]))
    let again = try CloudRecords.ckRecord(small, base: ck, spill: spill)
    let gone: CKAsset? = again["payloadAsset"]
    #expect(gone == nil)
    #expect(try CloudRecords.syncRecord(again) == small)
}

@Test func anAssetRecordCarriesItsFile() throws {
    let dir = cloudTempDir()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appending(path: "bytes")
    try Data("pdf".utf8).write(to: file)
    let record = SyncRecord(key: .asset(UUID(), sha: "abc"), schema: 1, payload: Data(), file: file)
    let ck = try CloudRecords.ckRecord(record, base: nil, spill: dir.appending(path: "spill"))
    let back = try #require(try CloudRecords.syncRecord(ck))
    #expect(back.key == record.key && back.schema == 1 && back.payload.isEmpty)
    #expect(back.file?.path == file.path)
}

@Test func recordsThisBuildCannotReadAreReported() throws {
    #expect(CloudRecords.key("NB-x/sticker/1") == nil)   // a kind from a newer build
    #expect(CloudRecords.key("no-slashes") == nil)
    let other = CKRecord(recordType: "page", recordID: CKRecord.ID(recordName: "NB-x/sticker/1", zoneID: CloudRecords.zoneID))
    other["schema"] = Int64(1)
    other["payload"] = Data([1])
    #expect(try CloudRecords.syncRecord(other) == nil)
    let empty = CKRecord(recordType: "page", recordID: CloudRecords.recordID(.page(UUID(), UUID())))
    #expect(throws: CloudRecords.ReadError.self) { try CloudRecords.syncRecord(empty) }
    empty["schema"] = Int64(1)
    #expect(throws: CloudRecords.ReadError.missingField("payload")) { try CloudRecords.syncRecord(empty) }
}

@Test func systemFieldsRoundTripAndBecomeTheBase() throws {
    let dir = cloudTempDir()
    let key = RecordKey.notebook(UUID())
    let ck = try CloudRecords.ckRecord(SyncRecord(key: key, payload: Data([1])), base: nil, spill: dir.appending(path: "s"))
    let back = try #require(CloudRecords.record(systemFields: CloudRecords.systemFields(ck)))
    #expect(back.recordID == ck.recordID && back.recordType == ck.recordType)
    let payload: Data? = back["payload"]
    #expect(payload == nil)   // system fields only
    #expect(CloudRecords.record(systemFields: Data([1, 2, 3])) == nil)

    // A record built on a cached base keeps the base's id as stored (the fake server keeps its version there).
    let owned = CKRecord(recordType: "notebook", recordID: CKRecord.ID(recordName: CloudRecords.recordName(key),
                                                                        zoneID: CKRecordZone.ID(zoneName: "Margin", ownerName: "v7")))
    let base = CloudRecords.record(systemFields: CloudRecords.systemFields(owned))
    let rebuilt = try CloudRecords.ckRecord(SyncRecord(key: key, payload: Data([2])), base: base, spill: dir.appending(path: "s"))
    #expect(rebuilt.recordID.zoneID.ownerName == "v7")
    #expect(try CloudRecords.syncRecord(rebuilt)?.payload == Data([2]))
}

@Test func statusFollowsOneRule() {
    typealias S = SyncStatus
    #expect(S.compute(isOn: false, outstanding: 3, offline: true, error: .quotaExceeded) == .off)
    #expect(S.compute(isOn: true, outstanding: 0, offline: true, error: .accountChanged) == .error(.accountChanged))
    #expect(S.compute(isOn: true, outstanding: 2, offline: true, error: nil) == .offline)
    #expect(S.compute(isOn: true, outstanding: 2, offline: false, error: nil) == .syncing)
    #expect(S.compute(isOn: true, outstanding: 0, offline: false, error: nil) == .synced)
}
