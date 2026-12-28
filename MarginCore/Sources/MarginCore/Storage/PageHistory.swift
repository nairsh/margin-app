import CryptoKit
import Foundation

// Per-page version history (ADR-009, docs/history.md). Only `NotebookWriter` touches this, under its lock.
//
// history/<PAGE-UUID>/versions.json   records (atomic rewrite)
// history/<PAGE-UUID>/<ULID>.pack     content-addressed blobs, written once, never modified
//
// Invariant R: every ref a record holds resolves from the page file on disk (live elements plus
// `sync.removed`) or from that page's packs. The writer packs any referenced value before the page file
// that drops it is written.

public struct PageVersion: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let pageID: UUID
    public let at: Date
    public let reason: VersionReason
    public let elementCount: Int

    /// Each version's time, "5:35 AM"; with seconds for those that would look the same on one day.
    public static func times(_ versions: [PageVersion]) -> [UUID: String] {
        func short(_ v: PageVersion) -> String { v.at.formatted(date: .omitted, time: .shortened) }
        let sameMinute = Dictionary(grouping: versions) { "\(Calendar.current.startOfDay(for: $0.at).timeIntervalSinceReferenceDate) \(short($0))" }
        return Dictionary(sameMinute.values.flatMap { group in
            group.map { ($0.id, group.count > 1 ? $0.at.formatted(date: .omitted, time: .standard) : short($0)) }
        }, uniquingKeysWith: { first, _ in first })   // versions.json isn't checked for repeated ids
    }
}

public struct VersionContent: Sendable {
    public let elements: [CanvasElement]
    public let paper: PaperStyle
    /// Refs that resolve nowhere: 0 normally.
    public let missing: Int
    /// The page's links then; nil for a version recorded before links were (ADR-019).
    public var links: [PageLink]? = nil
    /// The page's size and PDF turn then (ADR-028); nil for a version recorded before they were ("unknown": a restore
    /// uses the content as it is).
    public var shape: PageShape? = nil
}

public struct TrashedPage: Identifiable, Sendable {
    public var id: UUID { info.id }
    public let info: PageInfo
    public let trashedAt: Date?
}

/// `historyUnavailable`: the page's history is failing or is read-only (a newer format), so an
/// in-place restore could not keep the state it replaces. `restoreAsCopy` still works.
public enum HistoryError: Error, Equatable { case versionNotFound, incompleteVersion(missing: Int), historyUnavailable }

public enum VersionReason: String, Codable, Sendable {
    case baseline, pause, beforeSync, beforeRestore   // pre-image: the state just before a change
    case interval, close                              // post-image: the state being saved
    /// The page as an undo asked for it, where parts were changed on another device and so were kept (ADR-017).
    /// Pinned like `beforeRestore`. Its values may be in neither file, so it is packed like a pre-image.
    case undoSkipped
    var isPinned: Bool { self == .beforeRestore || self == .undoSkipped }
    var isPreImage: Bool { [.baseline, .pause, .beforeSync, .beforeRestore, .undoSkipped].contains(self) }
}

struct VersionRecord: Codable, Sendable {
    let id: UUID              // equals the capture id (used to drop duplicates)
    let at: Date
    let reason: VersionReason
    let elementCount: Int
    let paper: PaperStyle
    let chunks: Data          // n × 16-byte chunk refs
    /// The page's links (ADR-019). nil = recorded before links were; an additive key, so the format stays 1.
    var links: [PageLink]? = nil
    /// The page's size and PDF turn (ADR-028), so a restore can turn the version to the page's turn. nil = recorded
    /// before it was ("unknown"); an additive key, so the format stays as it is.
    var shape: PageShape? = nil

    /// Whole 16-byte refs only: a damaged `chunks` field must not trap the save path.
    var chunkRefs: [Ref] { stride(from: 0, to: chunks.count - 15, by: 16).map { Ref(chunks[chunks.startIndex + $0..<chunks.startIndex + $0 + 16]) } }
}

/// A capture queued by the document, written by the next save. `paper` is not in the spec's struct but
/// `VersionRecord` needs it (pages carry paper in `PageInfo`, not in `PageContent`).
struct VersionCapture: Sendable {
    let id: UUID
    let pageID: UUID
    let at: Date
    let reason: VersionReason
    let content: PageContent
    var links: [PageLink]? = nil
    let paper: PaperStyle
    /// The size and PDF turn that go with `content` (ADR-028).
    var shape: PageShape? = nil
}

enum HistoryFormat {
    /// The newest versions.json this build reads. It writes 2 only while the file holds an `undoSkipped` record
    /// (a reason format-1 builds can't decode; they then read the file as read-only), else 1.
    static let versionsFormat = 2
    static func versionsFormat(for records: [VersionRecord]) -> Int { records.contains { $0.reason == .undoSkipped } ? 2 : 1 }
    static let packFormat: UInt8 = 1
    static let magic: [UInt8] = Array("MGHP".utf8)

    /// Content-defined chunks of a ref list: a boundary after a ref whose `lo & 63 == 63`, forced at 256 refs.
    static func chunks(_ refs: [Ref]) -> [Data] {
        var out: [Data] = [], cur = Data()
        var n = 0
        cur.reserveCapacity(64 * 16)
        for r in refs {
            withUnsafeBytes(of: r.hi.bigEndian) { cur.append(contentsOf: $0) }
            withUnsafeBytes(of: r.lo.bigEndian) { cur.append(contentsOf: $0) }
            n += 1
            if r.lo & 63 == 63 || n == 256 { out.append(cur); cur = Data(); n = 0 }
        }
        if n > 0 { out.append(cur) }
        return out
    }

    static func refs(inChunk d: Data) -> [Ref] {
        stride(from: 0, to: d.count - 15, by: 16).map { Ref(d[d.startIndex + $0..<d.startIndex + $0 + 16]) }
    }

    /// ULID: 48-bit millis + 80 random bits, Crockford base32. Sorts by time.
    static func ulid(_ date: Date) -> String {
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        let ms = millis(date) & 0xFFFF_FFFF_FFFF
        var hi = ms << 16 | UInt64.random(in: 0...0xFFFF), lo = UInt64.random(in: 0...UInt64.max)
        var chars = [Character](repeating: "0", count: 26)
        for i in (0..<26).reversed() {
            chars[i] = alphabet[Int(lo & 31)]
            lo = lo >> 5 | hi << 59
            hi >>= 5
        }
        return String(chars)
    }
}

/// One pack file: `"MGHP" u8 format u32 count, count × {ref[16] u8 kind u32 offset u32 length},
/// u32 payloadLen u32 compressedLen, raw DEFLATE(payload)`. Little-endian. The table of contents is
/// uncompressed, so "which refs are packed" needs only header reads.
enum Pack {
    struct Entry: Sendable { var kind: UInt8; var offset: Int; var length: Int }
    enum Failure: Error { case corrupt, newer }

    static func encode(_ blobs: [(ref: Ref, kind: UInt8, data: Data)]) throws -> Data {
        var head = Data(HistoryFormat.magic), payload = Data()
        func u32(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(v).littleEndian, Array.init) }
        head.append(HistoryFormat.packFormat)
        head.append(contentsOf: u32(blobs.count))
        for b in blobs {
            head.append(contentsOf: b.ref.bytes)
            head.append(b.kind)
            head.append(contentsOf: u32(payload.count) + u32(b.data.count))
            payload.append(b.data)
        }
        let packed = try (payload as NSData).compressed(using: .zlib) as Data   // raw DEFLATE (RFC 1951)
        head.append(contentsOf: u32(payload.count) + u32(packed.count))
        return head + packed
    }

    /// The table of contents and where the compressed payload starts.
    static func toc(_ d: Data) throws -> (entries: [Ref: Entry], payloadLen: Int, body: Range<Int>) {
        let b = d.startIndex
        guard d.count >= 9, Array(d[b..<b + 4]) == HistoryFormat.magic else { throw Failure.corrupt }
        guard d[b + 4] <= HistoryFormat.packFormat else { throw Failure.newer }
        guard d[b + 4] == HistoryFormat.packFormat else { throw Failure.corrupt }
        func u32(_ at: Int) throws -> Int {
            guard at + 4 <= d.count else { throw Failure.corrupt }
            return d[b + at..<b + at + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        let count = try u32(5)
        var entries: [Ref: Entry] = [:], at = 9
        for _ in 0..<count {
            guard at + 25 <= d.count else { throw Failure.corrupt }
            entries[Ref(d[b + at..<b + at + 16])] = Entry(kind: d[b + at + 16], offset: try u32(at + 17), length: try u32(at + 21))
            at += 25
        }
        let payloadLen = try u32(at), compressed = try u32(at + 4)
        guard at + 8 + compressed == d.count else { throw Failure.corrupt }
        return (entries, payloadLen, at + 8..<d.count)
    }

    static func payload(_ d: Data) throws -> Data {
        let t = try toc(d)
        let body = d[d.startIndex + t.body.lowerBound..<d.startIndex + t.body.upperBound]
        let out = try (Data(body) as NSData).decompressed(using: .zlib) as Data
        guard out.count == t.payloadLen, t.entries.values.allSatisfy({ $0.offset + $0.length <= out.count }) else { throw Failure.corrupt }
        return out
    }
}

private struct VersionsFile: Codable {
    var format: Int
    var gcAt: Date
    var versions: [VersionRecord]
}

private struct FormatProbe: Decodable { var format: Int }

/// The loaded state of one page's history. Lazy per page, cached by the writer for the session.
final class PageHistory {
    let dir: URL
    private(set) var records: [VersionRecord] = []
    private(set) var recordIDs: Set<UUID> = []
    private(set) var gcAt: Date
    /// Packs left after this session's last GC (0 before one). The pile-up trigger counts from here.
    private(set) var packsAfterGC = 0
    /// Packed refs: which pack holds each one. Built from pack headers only, so the pack's contents may still be
    /// damaged: `isStored` tells. `find` moves a ref to a pack with a good copy when it meets a damaged one.
    private(set) var packed: [Ref: String] = [:]
    private(set) var packs: [String: [Ref: Pack.Entry]] = [:]
    /// Packs that failed to read: treated as absent, never deleted.
    private(set) var unreadable: Set<String> = []
    /// A quarantined versions.json exists: GC deletes no pack in this folder.
    private(set) var quarantined = false
    var memo = HashMemo()
    /// Union of element refs over stored records. Loaded only when a value leaves the page file.
    var inUse: Set<Ref>?
    /// Ref lists read this session. What a list says never changes, but this doesn't tell whether it is still on disk
    /// (GC may have deleted its pack): ask `isStored`.
    private var chunkCache: [Ref: [Ref]] = [:]
    /// Decompressed payloads, kept for one writer operation only.
    private var payloads: [String: Data] = [:]
    /// Packs found gone or damaged, kept for one writer operation only, so many versions don't each read them again.
    /// Never holds a pack that hit an I/O error.
    private var damaged: Set<String> = []
    /// A newer format: listed if readable, never written, never collected.
    private(set) var readOnly = false
    #if DEBUG
    /// Test hook: called with the pack's name before its payload is read; a throw stands for a failed disk read.
    var readFault: ((String) throws -> Void)?
    #endif

    private var versionsURL: URL { dir.appending(path: "versions.json") }

    /// Reads `versions.json` (quarantining an unreadable one) and every pack header.
    init(dir: URL, now: Date) throws {
        self.dir = dir
        gcAt = now
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return }
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        quarantined = names.contains { $0.hasPrefix("versions.corrupt-") }
        if let data = try Layout.readIfExists(versionsURL) {
            if let probe = try? JSONDecoder().decode(FormatProbe.self, from: data), probe.format > HistoryFormat.versionsFormat {
                readOnly = true
                // Listed if readable.
                if let f = try? JSONDecoder().decode(VersionsFile.self, from: data) { records = f.versions; gcAt = f.gcAt }
            } else if let f = try? JSONDecoder().decode(VersionsFile.self, from: data) {
                records = f.versions
                gcAt = f.gcAt
            } else {
                try fm.moveItem(at: versionsURL, to: dir.appending(path: "versions.corrupt-\(MarginCore.millis(Date())).json"))
                quarantined = true
            }
        }
        recordIDs = Set(records.map(\.id))
        for name in names where name.hasSuffix(".pack") {
            // An I/O error throws: a pack that can't be read right now must not look absent.
            guard let data = try Layout.readIfExists(dir.appending(path: name)) else { continue }
            do {
                let toc = try Pack.toc(data)
                index(name, toc.entries)
            } catch Pack.Failure.newer {
                readOnly = true
                unreadable.insert(name)
            } catch {
                unreadable.insert(name)
            }
        }
    }

    private func index(_ name: String, _ entries: [Ref: Pack.Entry]) {
        packs[name] = entries
        for r in entries.keys where packed[r] == nil { packed[r] = name }
    }

    var exists: Bool { !records.isEmpty || !packs.isEmpty || FileManager.default.fileExists(atPath: dir.path) }

    func endOperation() { payloads = [:]; damaged = [] }

    /// Creates `history/` and `history/<id>/` one level at a time, so a purged package can't reappear.
    private func ensureDir() throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: dir.path) else { return }
        let parent = dir.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) { try fm.createDirectory(at: parent, withIntermediateDirectories: false) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    }

    // MARK: Blobs

    func blob(_ r: Ref) -> Data? { try? find(r) }

    /// Whether a good copy is on disk; decides what a save has to store. A ref in the index is not enough: its pack
    /// may be damaged. A list in `chunkCache` isn't either.
    func isStored(_ r: Ref) -> Bool { blob(r) != nil }

    /// The bytes of `r` from any pack that has them undamaged (a ref is the hash of its bytes). nil: every copy is
    /// gone or damaged. Throws when there is no good copy but one couldn't be read right now (I/O).
    private func find(_ r: Ref) throws -> Data? {
        guard let first = packed[r] else { return nil }
        var failure: (any Error)?
        func copy(in name: String) -> Data? {
            do {
                guard let e = packs[name]?[r], let p = try payload(name) else { return nil }
                let d = p[p.startIndex + e.offset..<p.startIndex + e.offset + e.length]
                return Ref(of: d) == r ? d : nil
            } catch { failure = failure ?? error; return nil }
        }
        if let d = copy(in: first) { return d }
        for (name, entries) in packs where name != first && entries[r] != nil {
            if let d = copy(in: name) { packed[r] = name; return d }
        }
        if let failure { throw failure }
        return nil
    }

    /// A pack's decompressed payload. nil: the pack is gone or damaged. A disk error is tried once more, then thrown.
    private func payload(_ name: String) throws -> Data? {
        if let p = payloads[name] { return p }
        if damaged.contains(name) { return nil }
        func read() throws -> Data? {
            #if DEBUG
            try readFault?(name)
            #endif
            return try Layout.readIfExists(dir.appending(path: name))
        }
        let file: Data?
        do { file = try read() } catch { file = try read() }
        guard let data = file, let p = try? Pack.payload(data) else {
            damaged.insert(name)
            return nil
        }
        payloads[name] = p
        return p
    }

    func chunkRefs(_ c: Ref) -> [Ref]? { try? list(c) }

    /// The refs in chunk `c`. nil and throws: as for `find`.
    private func list(_ c: Ref) throws -> [Ref]? {
        if let cached = chunkCache[c] { return cached }
        guard let d = try find(c) else { return nil }
        let refs = HistoryFormat.refs(inChunk: d)
        chunkCache[c] = refs
        return refs
    }

    /// Element refs of a record, or nil when a chunk is unreadable.
    func elementRefs(_ r: VersionRecord) -> [Ref]? {
        var out: [Ref] = []
        let chunks = r.chunkRefs
        out.reserveCapacity(max(0, min(r.elementCount, chunks.count * 256)))   // the count is untrusted; a chunk holds ≤ 256
        for c in chunks { guard let refs = chunkRefs(c) else { return nil }; out += refs }
        return out
    }

    /// The element refs of `r` that can be read, for deciding what must be kept. `complete` is false when a chunk is
    /// gone or damaged: nobody can list its refs. Throws when a pack can't be read right now (I/O), so a passing disk
    /// error never looks like "nothing needs this value".
    private func neededRefs(_ r: VersionRecord) throws -> (refs: [Ref], complete: Bool) {
        var out: [Ref] = [], complete = true
        for c in r.chunkRefs {
            if let refs = try list(c) { out += refs } else { complete = false }
        }
        return (out, complete)
    }

    /// Cached only when every record could be read in full.
    func loadInUse() throws -> Set<Ref> {
        if let inUse { return inUse }
        var s = Set<Ref>(), complete = true
        for r in records {
            let needed = try neededRefs(r)
            s.formUnion(needed.refs)
            complete = complete && needed.complete
        }
        inUse = complete ? s : nil
        return s
    }

    func writePack(_ blobs: [(ref: Ref, kind: UInt8, data: Data)], now: Date) throws {
        guard !blobs.isEmpty else { return }
        try ensureDir()
        let name = HistoryFormat.ulid(now) + ".pack"
        let data = try Pack.encode(blobs)
        try data.write(to: dir.appending(path: name), options: .atomic)
        index(name, try Pack.toc(data).entries)
        for b in blobs { packed[b.ref] = name }   // another pack may hold a damaged copy
    }

    // MARK: Records

    func append(_ new: [VersionRecord]) throws {
        guard !new.isEmpty else { return }
        try saveRecords(records + new, gcAt: gcAt)
        for r in new {
            if let refs = elementRefs(r) { inUse?.formUnion(refs) } else { inUse = nil }
        }
    }

    private func saveRecords(_ rs: [VersionRecord], gcAt: Date) throws {
        try ensureDir()
        try Layout.write(VersionsFile(format: HistoryFormat.versionsFormat(for: rs), gcAt: gcAt, versions: rs), to: versionsURL)
        records = rs
        recordIDs = Set(rs.map(\.id))
        self.gcAt = gcAt
    }

    // MARK: GC

    /// Keeps the policy's records, then marks and sweeps. `fileRefs`: refs of the current page file.
    /// Deletes no pack while versions.json is quarantined or a kept version can't be read in full.
    func collect(now: Date, calendar: Calendar, policy: RetentionPolicy, trashedAt: Date?, fileRefs: Set<Ref>, pageFileBytes: Int) throws {
        guard !readOnly else { return }
        defer { packsAfterGC = packs.count }
        // Pack-held bytes each record needs: its chunks plus element values the page file doesn't hold.
        // Throws before anything is changed if a record can't be read right now: its values would look unused.
        // `partial`: a chunk is damaged. `lossy`: that, or a value that is nowhere any more.
        var needs: [UUID: Set<Ref>] = [:], partial: Set<UUID> = [], lossy: Set<UUID> = []
        var good: [Ref: Bool] = [:]   // versions share most values: each one is read and checked once
        func canRead(_ r: Ref) throws -> Bool {
            if let known = good[r] { return known }
            let ok = try find(r) != nil
            good[r] = ok
            return ok
        }
        for r in records {
            let needed = try neededRefs(r)
            if !needed.complete { partial.insert(r.id) }
            let values = needed.refs.filter { !fileRefs.contains($0) }
            if try !needed.complete || values.contains(where: { try !canRead($0) }) { lossy.insert(r.id) }
            needs[r.id] = Set(r.chunkRefs).union(values)
        }
        let keep = policy.keep(records, now: now, cal: calendar, trashedAt: trashedAt, damaged: lossy, liveBytes: { ids in
            ids.reduce(into: Set<Ref>()) { $0.formUnion(needs[$1] ?? []) }.reduce(0) { $0 + self.length($1) }
        }, pageFileBytes: pageFileBytes)
        let kept = records.filter { keep.contains($0.id) }
        let live = kept.reduce(into: Set<Ref>()) { $0.formUnion(needs[$1.id] ?? []) }
        // Below, only the pack a ref points at counts as holding it. Where there are copies, make that a good one.
        for (name, entries) in packs {
            for r in entries.keys where packed[r] != name && live.contains(r) { _ = try find(r) }
        }
        try saveRecords(kept, gcAt: now)

        // A kept version with a damaged chunk: nobody can say which values it needs, so no pack may go (THE-90).
        // The sweep starts again when the chunk is stored again (a new version with the same strokes needs it too) or
        // retention drops the version. One that is alone in its week can stay for good, and the packs with it.
        let unknown = kept.contains { partial.contains($0.id) }
        inUse = unknown ? nil : kept.reduce(into: Set<Ref>()) { $0.formUnion(elementRefs($1) ?? []) }
        guard !quarantined, !unknown else { return }
        let fm = FileManager.default
        var rewrite: [String] = [], copy: [(ref: Ref, kind: UInt8, data: Data)] = []
        for (name, entries) in packs where !unreadable.contains(name) {
            let own = entries.filter { packed[$0.key] == name }
            let liveRefs = own.keys.filter { live.contains($0) }
            if liveRefs.isEmpty { rewrite.append(name); continue }
            guard liveRefs.reduce(0, { $0 + own[$1]!.length }) * 2 < own.values.reduce(0, { $0 + $1.length }) else { continue }
            // Under half live: copy the live blobs out. An unreadable payload keeps the pack.
            let blobs = liveRefs.compactMap { r in blob(r).map { (ref: r, kind: own[r]!.kind, data: Data($0)) } }
            guard blobs.count == liveRefs.count else { continue }
            copy += blobs
            rewrite.append(name)
        }
        // Unindex the doomed packs first; refs another pack also holds point there instead.
        for name in rewrite {
            for r in packs[name]!.keys where packed[r] == name { packed[r] = nil }
            packs[name] = nil
        }
        for (name, entries) in packs { for r in entries.keys where packed[r] == nil { packed[r] = name } }
        try writePack(copy.filter { !isStored($0.ref) }, now: now)   // the other pack that has it may be damaged
        for name in rewrite { try? fm.removeItem(at: dir.appending(path: name)) }
    }

    func length(_ r: Ref) -> Int { packed[r].flatMap { packs[$0]?[r]?.length } ?? 0 }
}

/// Which versions to keep. Defaults: everything for an hour, hourly for a day, daily for 30 days, weekly after.
struct RetentionPolicy: Sendable {
    var keepAll: TimeInterval = 3_600, hourly: TimeInterval = 86_400, daily: TimeInterval = 30 * 86_400
    var pinFor: TimeInterval = 30 * 86_400
    var budget: (floor: Int, factor: Double) = (4 << 20, 0.5)

    /// `damaged`: versions that can't be read in full. They never take the place of one that can.
    func keep(_ rs: [VersionRecord], now: Date, cal: Calendar, trashedAt: Date?, damaged: Set<UUID> = [],
              liveBytes: (Set<UUID>) -> Int, pageFileBytes: Int) -> Set<UUID> {
        let newestFirst = rs.enumerated().sorted { ($0.element.at, $0.offset) > ($1.element.at, $1.offset) }.map(\.element)
        var protected: Set<UUID> = []
        // A record stamped while the clock ran ahead must not take the newest's place: skip future ones
        // (all in the future: the clock went back for good, so take the last written).
        if let newest = newestFirst.first(where: { $0.at <= now }) ?? rs.last { protected.insert(newest.id) }
        let readable = newestFirst.filter { !damaged.contains($0.id) }
        if let newest = readable.first(where: { $0.at <= now }) { protected.insert(newest.id) }
        for r in rs where r.reason.isPinned && now.timeIntervalSince(r.at) < pinFor { protected.insert(r.id) }
        if let trashedAt {
            for list in [newestFirst, readable] { if let anchor = list.first(where: { $0.at <= trashedAt }) { protected.insert(anchor.id) } }
        }

        struct Bucket: Hashable { var unit: Int; var start: Date }
        var keep = protected, seen: Set<Bucket> = []
        // Readable ones pick their slots first; a damaged one gets a slot only if it is still free.
        for r in readable + newestFirst.filter({ damaged.contains($0.id) }) {
            let age = now.timeIntervalSince(r.at)
            if age < keepAll { keep.insert(r.id); continue }
            let unit: Calendar.Component = age < hourly ? .hour : age < daily ? .day : .weekOfYear
            let start = cal.dateInterval(of: unit, for: r.at)?.start ?? r.at
            if seen.insert(Bucket(unit: unit == .hour ? 0 : unit == .day ? 1 : 2, start: start)).inserted { keep.insert(r.id) }
        }
        // Budget: thin the oldest unprotected versions. Protected ones always beat the budget.
        // ponytail: recomputes the union per removal (O(records × refs)); incremental counts if pages get huge histories.
        let cap = max(budget.floor, Int(budget.factor * Double(pageFileBytes)))
        for r in newestFirst.reversed() where keep.contains(r.id) && !protected.contains(r.id) {
            guard liveBytes(keep) > cap else { break }
            keep.remove(r.id)
        }
        return keep
    }
}
