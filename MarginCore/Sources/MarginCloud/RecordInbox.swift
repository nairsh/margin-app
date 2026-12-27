import Foundation
import MarginCore

/// Fetched records that can't be merged yet (their notebook is missing, or a newer build wrote them). The engine has
/// moved past them, so each is kept in a file until it merges: one per record name, and a newer copy replaces an older
/// one (merging either is safe, the joins are idempotent).
@MainActor final class RecordInbox {
    struct Full: LocalizedError {
        var errorDescription: String? { "too many records are waiting for their notebook" }
    }

    private struct Parked: Codable {
        var name: String
        var schema: Int
        var payload: Data
        var hasFile: Bool
        /// The server's system fields, stored when the record merges. Nil in plists from before they were kept.
        var systemFields: Data?
    }

    /// The most it holds; a record past it holds the fetch (shown as a problem) instead of being dropped.
    var limit = (count: 20_000, bytes: 512 << 20)
    private let dir: URL
    /// Counted on first use.
    private lazy var usage: (count: Int, bytes: Int) = names.reduce(into: (count: 0, bytes: 0)) {
        $0.count += 1
        $0.bytes += bytes($1) ?? 0
    }

    init(dir: URL) { self.dir = dir }

    /// At most half the limits in use, so a restart doesn't fill it again at once.
    var hasRoom: Bool { usage.count <= limit.count / 2 && usage.bytes <= limit.bytes / 2 }

    /// The record names in it.
    var names: [String] {
        files.filter { $0.pathExtension == "plist" }
            .map { $0.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "|", with: "/") }.sorted()
    }

    func park(name: String, _ c: (schema: Int, payload: Data, file: URL?), tag: Data?) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = bytes(name), new = c.payload.count + (c.file.map(fileSize) ?? 0)
        let after = (count: usage.count + (old == nil ? 1 : 0), bytes: usage.bytes + new - (old ?? 0))
        guard after.count <= limit.count, after.bytes <= limit.bytes else { throw Full() }
        let file = assetFile(name)
        if let src = c.file, src.standardizedFileURL != file.standardizedFileURL {
            try? fm.removeItem(at: file)
            // Moved, not copied: a parked PDF or recording is not stored twice. The engine's download is
            // temporary anyway; copy only when it can't be moved.
            do { try fm.moveItem(at: src, to: file) } catch { try fm.copyItem(at: src, to: file) }
            // On the disk before the plist says it is here: a parked record isn't fetched again (ADR-033).
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.synchronize()
        }
        let parked = Parked(name: name, schema: c.schema, payload: c.payload, hasFile: c.file != nil, systemFields: tag)
        try PropertyListEncoder().encode(parked).write(to: plist(name), options: .atomic)
        usage = after
    }

    func remove(_ name: String) {
        guard let bytes = bytes(name) else { return }
        usage = (usage.count - 1, usage.bytes - bytes)
        try? FileManager.default.removeItem(at: plist(name))
        try? FileManager.default.removeItem(at: assetFile(name))
    }

    /// The records of the zones that `canMerge`, minus the names in `skipping`, each with its server system fields.
    /// `hasNotebook`: a Notebook record this build can read waits here too, so the notebook can be built.
    func records(skipping: Set<String>, where canMerge: (_ zone: String, _ hasNotebook: Bool) -> Bool)
        -> (records: [SyncRecord], tags: [RecordKey: Data]) {
        let keys = names.filter { !skipping.contains($0) }.compactMap { name in CloudRecords.key(name).map { (name: name, key: $0) } }
        let buildable = Set(keys.filter {
            $0.key.kind == .notebook && (read($0.name)?.schema ?? .max) <= SyncRecord.currentSchema
        }.map(\.key.zone))
        var records: [SyncRecord] = [], tags: [RecordKey: Data] = [:]
        for (name, key) in keys where canMerge(key.zone, buildable.contains(key.zone)) {
            guard let p = read(name) else { continue }
            records.append(SyncRecord(key: key, schema: p.schema, payload: p.payload, file: p.hasFile ? assetFile(name) : nil))
            tags[key] = p.systemFields
        }
        return (records, tags)
    }

    /// Asset files without a record: a park interrupted before the record was kept (the fetch was held, so the record
    /// comes again).
    func removeOrphanFiles() {
        let files = files // one listing for both: if a second one failed, files of kept records would look like orphans
        let kept = Set(files.filter { $0.pathExtension == "plist" }.map { $0.deletingPathExtension().lastPathComponent })
        for url in files where url.pathExtension == "file" && !kept.contains(url.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Files

    private var files: [URL] { (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] }

    /// Record names hold "/", which can't be in a file name.
    private func base(_ name: String) -> URL { dir.appending(path: name.replacingOccurrences(of: "/", with: "|")) }
    private func plist(_ name: String) -> URL { base(name).appendingPathExtension("plist") }
    private func assetFile(_ name: String) -> URL { base(name).appendingPathExtension("file") }

    private func read(_ name: String) -> Parked? {
        (try? Data(contentsOf: plist(name))).flatMap { try? PropertyListDecoder().decode(Parked.self, from: $0) }
    }

    private func fileSize(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    /// The payload and file bytes of a record in here; nil when there is none under that name.
    private func bytes(_ name: String) -> Int? { read(name).map { $0.payload.count + fileSize(assetFile(name)) } }
}
