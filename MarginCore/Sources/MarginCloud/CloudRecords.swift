import CloudKit
import Foundation
import MarginCore

/// SyncRecord <-> CKRecord (ADR-014, docs/sync.md "CloudKit adapter"). Pure, apart from writing a large payload
/// to a file so it can go out as a CKAsset.
///
/// One custom zone per library holds every record. Record name: "<key.zone>/<kind>/<key.name>". Record type: the
/// kind. Fields:
/// - `schema` (Int64): the lowest app schema that reads the record. A newer one is held, never resaved.
/// - `payload` (bytes): lzfse(JSON) of the value, unless `SyncRecord.shipAsAsset` (over 700 KB).
/// - `payloadAsset` (CKAsset): the same bytes as a file, when larger (a CKRecord holds at most 1 MB).
/// - `file` (CKAsset): the bytes of an asset record (a PDF, an image, a recording).
public enum CloudRecords {
    public static let zoneName = "Margin"
    public static let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)

    enum Field {
        static let schema = "schema", payload = "payload", payloadAsset = "payloadAsset", file = "file"
    }

    public enum ReadError: Error, Equatable {
        /// The record has no `schema` field, or neither payload field.
        case missingField(String)
        /// An asset whose bytes were not downloaded (`CKError.serverRecord` after a conflict never has them).
        case assetNotDownloaded(String)
    }

    public static func recordName(_ key: RecordKey) -> String { "\(key.zone)/\(key.kind.rawValue)/\(key.name)" }

    public static func recordID(_ key: RecordKey) -> CKRecord.ID { CKRecord.ID(recordName: recordName(key), zoneID: zoneID) }

    /// nil for a record this build can't name (another zone, or a kind added by a newer build).
    public static func key(_ name: String) -> RecordKey? {
        let parts = name.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let kind = RecordKey.Kind(rawValue: String(parts[1])) else { return nil }
        return RecordKey(zone: String(parts[0]), kind: kind, name: String(parts[2]))
    }

    /// Only the zone name is compared: the owner name of fetched records is the server's business.
    public static func key(_ id: CKRecord.ID) -> RecordKey? {
        id.zoneID.zoneName == zoneName ? key(id.recordName) : nil
    }

    /// The CKRecord to save. `base` is the cached server copy (system fields only), so the change tag matches what
    /// the server has; without one this is a new record. A large payload is written to `spill` and sent from there.
    public static func ckRecord(_ record: SyncRecord, base: CKRecord?, spill: URL) throws -> CKRecord {
        let name = recordName(record.key)
        let ck = base.flatMap { $0.recordID.recordName == name ? $0 : nil }
            ?? CKRecord(recordType: record.key.kind.rawValue, recordID: recordID(record.key))
        ck[Field.schema] = Int64(record.schema)
        if record.shipAsAsset {
            try FileManager.default.createDirectory(at: spill.deletingLastPathComponent(), withIntermediateDirectories: true)
            try record.payload.write(to: spill, options: .atomic)
            ck[Field.payloadAsset] = CKAsset(fileURL: spill)
            ck[Field.payload] = nil as Data?
        } else {
            ck[Field.payload] = record.payload
            ck[Field.payloadAsset] = nil as CKAsset?
        }
        ck[Field.file] = record.file.map { CKAsset(fileURL: $0) }
        return ck
    }

    /// The schema, payload and asset file of a fetched record. Throws when a field it needs is missing or an asset
    /// was not downloaded. Asset records carry no payload.
    public static func contents(_ ck: CKRecord) throws -> (schema: Int, payload: Data, file: URL?) {
        let name = ck.recordID.recordName
        guard let schema: Int64 = ck[Field.schema] else { throw ReadError.missingField(Field.schema) }
        var file: URL?
        if let asset: CKAsset = ck[Field.file] {
            guard let url = asset.fileURL else { throw ReadError.assetNotDownloaded(name) }
            file = url
        }
        if let asset: CKAsset = ck[Field.payloadAsset] {
            guard let url = asset.fileURL else { throw ReadError.assetNotDownloaded(name) }
            return (Int(schema), try Data(contentsOf: url), file)
        }
        if let payload: Data = ck[Field.payload] { return (Int(schema), payload, file) }
        guard file != nil else { throw ReadError.missingField(Field.payload) }
        return (Int(schema), Data(), file)
    }

    /// nil when this build can't name the record (see `key(_:)`); the caller keeps it for a later build.
    public static func syncRecord(_ ck: CKRecord) throws -> SyncRecord? {
        guard let key = key(ck.recordID) else { return nil }
        let c = try contents(ck)
        return SyncRecord(key: key, schema: c.schema, payload: c.payload, file: c.file)
    }

    /// The record's system fields (id, type, change tag), to store next to the engine state.
    public static func systemFields(_ ck: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        ck.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    /// A record holding only the stored system fields: the base for the next save of that record.
    public static func record(systemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}
