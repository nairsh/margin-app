import CryptoKit
import Foundation
import Observation

/// What the library grid needs to show a notebook without opening it.
/// Lives in index.bin, a cache rebuilt from the packages whenever it is missing or stale (`LibraryIndex`).
public struct NotebookSummary: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var coverColor: ColorRGBA
    public var folderIDs: Set<Folder.ID>
    public var tagIDs: Set<Tag.ID>
    public var isFavorite: Bool
    public var createdAt: Date
    public var modifiedAt: Date
    public var lastOpenedAt: Date?
    public var deletedAt: Date?
    public var pageCount: Int
    public var firstPageID: PageInfo.ID?
    public var defaultPaper: PaperStyle
    /// Live pages with at least one tag or link, in page order. No full page list: 5,000 notebooks × 50 pages
    /// would add ~9.5 MB to the index.
    public var annotatedPages: [AnnotatedPage]
    /// Any live page sits on a PDF.
    public var hasPDF: Bool
    /// Tags on trashed pages, so `deleteTag` finds them without opening every notebook. Not shown anywhere.
    var trashedPageTagIDs: Set<Tag.ID>

    /// The tags on the notebook and on any of its pages.
    var allTagIDs: Set<Tag.ID> { annotatedPages.reduce(into: tagIDs.union(trashedPageTagIDs)) { $0.formUnion($1.tagIDs) } }
}

extension NotebookSummary {
    /// O(pages).
    public init(_ n: Notebook) {
        id = n.id; title = n.title; coverColor = n.coverColor
        folderIDs = n.folderIDs; tagIDs = n.tagIDs; isFavorite = n.isFavorite
        createdAt = n.createdAt; modifiedAt = n.modifiedAt
        lastOpenedAt = n.lastOpenedAt; deletedAt = n.deletedAt
        pageCount = n.pages.count; firstPageID = n.pages.first?.id; defaultPaper = n.defaultPaper
        annotatedPages = n.pages.enumerated().compactMap { i, p in
            p.tagIDs.isEmpty && p.links.isEmpty ? nil : AnnotatedPage(pageID: p.id, index: i, tagIDs: p.tagIDs, links: p.links)
        }
        hasPDF = n.pages.contains { $0.pdfBacking != nil }
        trashedPageTagIDs = n.sync?.trashedPages.reduce(into: []) { $0.formUnion($1.tagIDs) } ?? []
    }
}

public enum StorageError: Error, Equatable {
    /// Written by another app version. Refused so we never overwrite data we don't understand.
    case unsupportedFormatVersion(found: Int, supported: Int)
    /// File exists but can't be decoded. Left untouched on disk.
    case corruptFile(URL)
    case corruptPage(PageInfo.ID)
    case notebookNotFound(UUID)
    case pageNotFound(PageInfo.ID)
    /// The notebook was purged while this document was still open.
    case notebookDeleted(UUID)
    /// library.json failed to load, so writing it would wipe the user's folders and tags.
    case libraryNotLoaded
    case folderCycle
    case tagNameTaken(String)
    /// A notebook keeps at least one page.
    case lastPage
}

/// Disk layout and the read/write helpers shared by the library and documents.
enum Layout {
    static let packageExtension = "margin"

    static func notebooksDir(_ root: URL) -> URL { root.appending(path: "Notebooks", directoryHint: .isDirectory) }
    static func package(_ root: URL, _ id: UUID) -> URL {
        notebooksDir(root).appending(path: "\(id.uuidString).\(packageExtension)", directoryHint: .isDirectory)
    }
    static func notebookFile(_ package: URL) -> URL { package.appending(path: "notebook.json") }
    static func pagesDir(_ package: URL) -> URL { package.appending(path: "pages", directoryHint: .isDirectory) }
    static func pageFile(_ package: URL, _ id: PageInfo.ID) -> URL { pagesDir(package).appending(path: "\(id.uuidString).json") }
    static func assetsDir(_ package: URL) -> URL { package.appending(path: "assets", directoryHint: .isDirectory) }
    /// A hidden folder in Notebooks/ where a notebook is built before one rename moves it into place. The prefixes
    /// are swept at load (a crash mid-build).
    static func staging(_ root: URL, _ prefix: String, _ id: UUID) -> URL {
        notebooksDir(root).appending(path: "\(prefix)\(id.uuidString)", directoryHint: .isDirectory)
    }
    static let stagingPrefixes = [".incoming-", ".duplicate-", ".import-"]
    /// Creates the package folder with its pages/ and assets/.
    static func createPackage(_ package: URL) throws {
        try FileManager.default.createDirectory(at: pagesDir(package), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: assetsDir(package), withIntermediateDirectories: true)
    }

    /// Stores the bytes under their SHA-256, once; never rewritten. Creates `assets/` but never the
    /// package itself, so a purged notebook can't reappear.
    static func storeAsset(_ data: Data, kind: AssetRef.Kind, in package: URL) throws -> AssetRef {
        let staged = try stageAsset(data, kind: kind, in: package)
        try staged.commit()
        return staged.ref
    }

    /// The slow half of `storeAsset`: hashed and written under a temp name in `assets/`. `StagedAsset.commit` is the rest.
    static func stageAsset(_ data: Data, kind: AssetRef.Kind, in package: URL) throws -> StagedAsset {
        let staged = StagedAsset(ref: AssetRef(data: data, kind: kind), dir: try existingAssetsDir(package))
        if !staged.isStored { try data.write(to: staged.temp) }
        return staged
    }

    /// `stageAsset` for a file, copied and hashed in 1 MiB pieces in one pass; stops at the next piece when the task is
    /// cancelled. The hash is of the bytes written, so a source that changes meanwhile can't end up under a wrong name.
    static func stageAsset(copying src: URL, kind: AssetRef.Kind, in package: URL) throws -> StagedAsset {
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: src) } catch let e as CocoaError {
            // FileHandle words this as a failed save ("You don't have permission to save…"); say what happened.
            let code: CocoaError.Code = switch e.code {
            case .fileNoSuchFile: .fileReadNoSuchFile
            case .fileWriteNoPermission: .fileReadNoPermission
            default: .fileReadUnknown
            }
            throw CocoaError(code, userInfo: [NSFilePathErrorKey: src.path])
        }
        defer { try? input.close() }
        let dir = try existingAssetsDir(package), temp = StagedAsset.temp(in: dir)
        do {
            try Data().write(to: temp)
            let output = try FileHandle(forWritingTo: temp)
            defer { try? output.close() }
            var sha = SHA256(), count = 0
            while try autoreleasepool(invoking: {
                let piece = try input.read(upToCount: 1 << 20) ?? Data()
                try Task.checkCancellation()
                guard !piece.isEmpty else { return false }
                sha.update(data: piece)
                count += piece.count
                try output.write(contentsOf: piece)
                return true
            }) {}
            return StagedAsset(ref: AssetRef(id: sha.finalize().hex, kind: kind, byteCount: count), dir: dir, temp: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    private static func existingAssetsDir(_ package: URL) throws -> URL {
        let dir = assetsDir(package)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        return dir
    }

    /// How old a temp file must be before no write can still be using it.
    static let staleTempAge: TimeInterval = 86_400

    /// Deletes temp files a crash left in `assets/` (THE-88): `.<UUID>.tmp` of `StagedAsset` and `storeAsset(fileAt:)`, and
    /// `.dat.nosync…` of Foundation's atomic writes. An asset is named by its hash, so it can't match.
    /// The age is that of the last status change: a copy keeps its source's modification date, so a copy still
    /// running could look years old. A date in the future: the file stays.
    static func sweepStaleAssetTemps(in package: URL, olderThan age: TimeInterval = staleTempAge, now: Date = .now) {
        let fm = FileManager.default, dir = assetsDir(package)
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where isAssetTemp(name) {
            let url = dir.appending(path: name)
            var st = Darwin.stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { continue }
            #if os(Linux)   // only the Linux test build
            let changed = st.st_ctim.tv_sec
            #else
            let changed = st.st_ctimespec.tv_sec
            #endif
            guard now.timeIntervalSince1970 - Double(changed) > age else { continue }
            try? fm.removeItem(at: url)
        }
    }

    private static func isAssetTemp(_ name: String) -> Bool {
        if name.hasPrefix(".dat.nosync") { return true }
        return name.hasPrefix(".") && name.hasSuffix(".tmp") && UUID(uuidString: String(name.dropFirst().dropLast(4))) != nil
    }

    static func write(_ value: some Encodable, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    /// nil when the file doesn't exist; any other read failure throws.
    static func readIfExists(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url, options: .mappedIfSafe) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data, from url: URL) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw StorageError.corruptFile(url) }
    }

    /// Like `decode`, for the version number: damage after it doesn't hide it. So a file from a newer Margin is refused
    /// as newer even when it is damaged too, and never offered for repair (ADR-032).
    static func decodeVersion<T: Decodable>(_ type: T.Type, _ data: Data, from url: URL) throws -> T {
        do { return try decode(type, data, from: url) } catch {
            guard let left = JSONSalvage.readable(data), let probe = try? JSONDecoder().decode(type, from: left.data) else { throw error }
            return probe
        }
    }

    private struct VersionProbe: Decodable { var formatVersion: Int }

    /// A file of another version is refused rather than misread.
    static func readNotebook(_ package: URL) throws -> Notebook { try readNotebook(package, as: Notebook.self, version: \.formatVersion) }

    /// notebook.json without what only an open notebook needs: a good part of the file, and most of the time to read it.
    struct PageList: Decodable {
        struct Page: Decodable { let id: UUID, bookmark: String? }
        let formatVersion: Int
        let pages: [Page]
    }
    static func readPageList(_ package: URL) throws -> PageList { try readNotebook(package, as: PageList.self, version: \.formatVersion) }

    private static func readNotebook<T: Decodable>(_ package: URL, as type: T.Type, version: (T) -> Int) throws -> T {
        let url = notebookFile(package)
        guard let data = try readIfExists(url) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url]) }
        // Nearly every file is a good one of this version: only another one is parsed twice, to tell newer from damaged.
        let read = try? JSONDecoder().decode(type, from: data)
        let found = try read.map(version) ?? decodeVersion(VersionProbe.self, data, from: url).formatVersion
        guard found == Notebook.currentFormatVersion else {
            throw StorageError.unsupportedFormatVersion(found: found, supported: Notebook.currentFormatVersion)
        }
        guard let read else { throw StorageError.corruptFile(url) }
        return read
    }
}

/// Owns the library: notebook summaries, folders and tags. All file IO is synchronous on the main actor.
/// ponytail: main-actor IO; move encoding off-main if library ops show up in hitch traces.
@MainActor @Observable
public final class LibraryStore {
    /// library.json.
    struct LibraryFile: Codable {
        /// A file of another version is refused.
        static let currentVersion = 3

        var version = currentVersion
        var folders: [Folder] = []
        var tags: [Tag] = []
        var smartFolders: [SmartFolder] = []
        var sync = LibrarySyncMeta()
    }

    struct WeakDocument { weak var doc: NotebookDocument? }

    public let rootURL: URL
    var summaries: [UUID: NotebookSummary] = [:] {
        didSet { summaryRevision &+= 1 }
    }
    /// What notebook.json says, for the notebooks whose entry in `summaries` has a change that isn't saved yet
    /// (`updateNotebook`). The index file and the search index follow the files, so a crash can't leave them ahead.
    @ObservationIgnored private var savedSummaries: [UUID: NotebookSummary] = [:]
    /// Set by `DocumentSavers`: saves the document off the main actor, at once. False when it won't, because saving
    /// this document is failing: `updateNotebook` then saves itself, so its caller gets the error.
    @ObservationIgnored var saveSoon: (@MainActor (NotebookDocument) -> Bool)?
    /// Includes soft-deleted folders (tombstones for future sync).
    var allFolders: [Folder] = [] {
        didSet { folderRevision &+= 1 }
    }
    /// Includes deleted tags (tombstones). Every read path filters by live tags (ADR-010).
    var allTags: [Tag] = [] {
        didSet { tagRevision &+= 1 }
    }
    /// Includes deleted smart folders (tombstones).
    var allSmartFolders: [SmartFolder] = [] {
        didSet { smartFolderRevision &+= 1 }
    }
    /// Field stamps of library items (library.json's `sync` block).
    @ObservationIgnored var librarySync = LibrarySyncMeta()
    /// Folders, tags and smart folders with their stamps, as library.json holds them.
    var library: LibraryFile {
        get { LibraryFile(folders: allFolders, tags: allTags, smartFolders: allSmartFolders, sync: librarySync) }
        set {
            allFolders = newValue.folders
            allTags = newValue.tags
            allSmartFolders = newValue.smartFolders
            librarySync = newValue.sync
        }
    }
    /// Purged notebook -> the copy that keeps its unseen work (this session): where a recording still running at the
    /// purge goes (`saveRecording`).
    @ObservationIgnored public internal(set) var recoveredCopies: [UUID: UUID] = [:]

    // Bumped with every change to the list of that name. The lists the app reads below are made once per revision, and
    // reading one observes its revision.
    private var summaryRevision: UInt64 = 0
    private var folderRevision: UInt64 = 0
    private var tagRevision: UInt64 = 0
    private var smartFolderRevision: UInt64 = 0
    /// Bumped when notebooks are added, removed, or their content/metadata (not `lastOpenedAt`) changes.
    /// Root observers watch this token instead of comparing the full `notebooks` array.
    public private(set) var contentVersion: UInt64 = 0

    /// Changes with every list of notebooks or folders. Unlike `contentVersion` also when a notebook is opened
    /// (Recents) or a folder changes. For `LibraryLists`.
    struct ListRevision: Equatable { let summaries, folders: UInt64 }
    var listRevision: ListRevision { ListRevision(summaries: summaryRevision, folders: folderRevision) }

    /// A value made from library state, kept until the state's revision changes.
    private struct Cached<Revision: Equatable, Value> {
        private var kept: (revision: Revision, value: Value)?

        mutating func value(at revision: Revision, _ make: () -> Value) -> Value {
            if let kept, kept.revision == revision { return kept.value }
            let value = make()
            kept = (revision, value)
            return value
        }
    }

    private struct NotebookLists {
        var live: [NotebookSummary] = []
        var trashed: [NotebookSummary] = []
        /// By live folder; nil = in no live folder.
        var byFolder: [Folder.ID?: [NotebookSummary]] = [:]
        var tagCounts: [Tag.ID: Int] = [:]
    }

    private struct FolderLists {
        var live: [Folder] = []
        var byID: [Folder.ID: Folder] = [:]
        var children: [Folder.ID?: [Folder]] = [:]
    }

    @ObservationIgnored private var cachedNotebooks = Cached<ListRevision, NotebookLists>()
    @ObservationIgnored private var cachedFolders = Cached<UInt64, FolderLists>()
    @ObservationIgnored private var cachedTags = Cached<UInt64, [Tag]>()
    @ObservationIgnored private var cachedSmartFolders = Cached<UInt64, [SmartFolder]>()

    private var notebookLists: NotebookLists {
        cachedNotebooks.value(at: listRevision) {
            let liveFolders = folderLists.byID
            var lists = NotebookLists()
            for s in summaries.values {
                if s.deletedAt == nil { lists.live.append(s) } else { lists.trashed.append(s) }
            }
            lists.live.sort { $0.modifiedAt > $1.modifiedAt }
            lists.trashed.sort { $0.deletedAt! > $1.deletedAt! }
            for s in lists.live {
                let folders = s.folderIDs.filter { liveFolders[$0] != nil }
                for id in folders { lists.byFolder[id, default: []].append(s) }
                if folders.isEmpty { lists.byFolder[nil, default: []].append(s) }
                for id in s.tagIDs { lists.tagCounts[id, default: 0] += 1 }
            }
            return lists
        }
    }

    private var folderLists: FolderLists {
        cachedFolders.value(at: folderRevision) {
            let live = allFolders.filter { $0.deletedAt == nil }
            let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            func inCycle(_ id: Folder.ID) -> Bool {
                var seen: Set<Folder.ID> = [], next = byID[id]?.parentID
                while let c = next {
                    if c == id { return true }
                    guard seen.insert(c).inserted else { return false }
                    next = byID[c]?.parentID
                }
                return false
            }
            var lists = FolderLists()
            for var folder in live {
                if let p = folder.parentID, byID[p] == nil || inCycle(folder.id) { folder.parentID = nil }
                lists.live.append(folder)
                lists.byID[folder.id] = folder
                lists.children[folder.parentID, default: []].append(folder)
            }
            return lists
        }
    }

    public var tags: [Tag] {
        cachedTags.value(at: tagRevision) { allTags.filter { $0.deletedAt == nil } }
    }
    public var smartFolders: [SmartFolder] {
        cachedSmartFolders.value(at: smartFolderRevision) { allSmartFolders.filter { $0.deletedAt == nil } }
    }
    /// This device's preferences (`settings.json`): AI switches and the spellcheck dictionary. Read by `load()`.
    public private(set) var settings = LibrarySettings()
    /// Packages that couldn't be read (corrupt or from a newer app). Never modified or deleted.
    internal(set) var unreadableNotebookIDs: [UUID] = []
    /// What the library says about them. nil = every notebook could be read.
    public var unreadableNotice: String? { Self.unreadableNotice(unreadableIDs.count) }
    nonisolated static func unreadableNotice(_ count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "1 notebook couldn't be read. Its files are kept."
        default: "\(count) notebooks couldn't be read. Their files are kept."
        }
    }
    /// Notebooks whose notebook.json is damaged, so `repairNotebook` can rebuild it (ADR-032). Never one that just
    /// can't be read right now, or is from another version. Found when the index is rebuilt and when one is opened, so
    /// one of these can still have its tile.
    public internal(set) var damagedNotebookIDs: Set<UUID> = []
    /// Why folders and tags can't be shown or changed. nil = library.json was read (or there is none yet).
    public internal(set) var libraryProblem: LibraryProblem?
    /// `load` listed every notebook and failed only because of `libraryProblem`, which has its own message.
    public private(set) var stoppedOnlyAtLibraryFile = false
    /// True after `load()` read the index without rebuilding. Exposed for tests and diagnostics.
    private(set) var lastLoadUsedIndex = false
    @ObservationIgnored var libraryLoaded = false
    @ObservationIgnored var openDocs: [UUID: WeakDocument] = [:]
    /// Strong refs to documents with unsaved changes, queued versions or unwritten undo steps, so those survive the
    /// app dropping its reference. `saveAll()` writes and releases them.
    @ObservationIgnored var unsavedDocs: [UUID: NotebookDocument] = [:]
    /// Tests lower it.
    @ObservationIgnored var assetTempAge = Layout.staleTempAge
    /// When this device first saw each trashed notebook (`trashSeen`), read once from .sync/trash-seen.json.
    @ObservationIgnored var trashSightings: [UUID: TrashSighting]?
    /// Purge tombstones (ADR-015), from .sync/purged.json: these ids are final and never come back.
    @ObservationIgnored var purged: [UUID: PurgeState] = [:]
    /// purged.json is there but can't be read (a newer app, damage). Until it can, notebooks not on this device are
    /// never built from records (one may be purged), nothing is purged here, and tombstones to resend stay pending.
    /// The adapter shows it as a sync problem.
    public private(set) var purgeListUnreadable = false
    #if DEBUG
    /// Test seam: called at "staged", "merged" and "beforeMove" while a notebook is built from records.
    @ObservationIgnored var materializeFault: ((String) throws -> Void)?
    /// Test seam: called at "beforeMove" while a bundle import is built in staging.
    @ObservationIgnored var importFault: ((String) throws -> Void)?
    /// Test seam: called in a repair once the damaged file has its second name, before the rebuilt one is written.
    @ObservationIgnored var repairFault: (() throws -> Void)?
    /// Test seam: parts of the purge keep test turned off, to prove each one matters.
    @ObservationIgnored var keepTestOff: Set<KeepReason> = []
    #endif
    /// Bundle imports still in staging: their keys are pending but the notebook isn't in place yet, so a send
    /// in that gap leaves them pending instead of reading them as gone. Memory only: after a crash the
    /// staging folder is swept and the keys really are gone.
    @ObservationIgnored var importing: Set<UUID> = []
    @ObservationIgnored private let indexWriter = IndexWriter()
    /// Bumped on every index write. Internal for tests.
    @ObservationIgnored private(set) var indexGeneration: UInt64 = 0
    /// > 0 inside `withOneIndexWrite`: index writes are deferred to its end.
    @ObservationIgnored private var deferIndexWrites = 0
    @ObservationIgnored private var indexDirty = false

    /// Stamps local changes and tracks the records waiting to be sent.
    public let sync: SyncTracker

    /// `gc`: the tombstone GC switch (`SyncTracker.gcEnabled`), off by default.
    public init(rootURL: URL, now: @escaping @Sendable () -> UInt64 = SyncTracker.wallMillis, gc: Bool = false) {
        self.rootURL = rootURL
        self.sync = SyncTracker(rootURL: rootURL, now: now, gc: gc)
    }

    /// Live notebooks (not in trash), most recently modified first.
    public var notebooks: [NotebookSummary] { notebookLists.live }

    /// `notebooks` as their files say, without a change that is still being saved: what the search index reads.
    public var savedNotebooks: [NotebookSummary] {
        savedSummaries.isEmpty ? notebooks : summariesOnDisk.values.filter { $0.deletedAt == nil }.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    private var summariesOnDisk: [UUID: NotebookSummary] {
        var s = summaries
        for (id, saved) in savedSummaries where s[id] != nil { s[id] = saved }
        return s
    }

    /// The live (not trashed) notebook with this id. O(1), without sorting `notebooks`.
    public func summary(_ id: UUID) -> NotebookSummary? {
        _ = summaryRevision
        return summaries[id].flatMap { $0.deletedAt == nil ? $0 : nil }
    }

    public var trashedNotebooks: [NotebookSummary] { notebookLists.trashed }

    /// Live folders. A folder whose parent is deleted, missing, or in a cycle with it (two devices moved folders into
    /// each other) shows at the top level; library.json keeps the stored parent, so a later move still merges.
    public var folders: [Folder] { folderLists.live }

    public func folder(for id: Folder.ID) -> Folder? { folderLists.byID[id] }

    /// nil = top-level folders.
    public func childFolders(of parentID: Folder.ID?) -> [Folder] { folderLists.children[parentID] ?? [] }

    /// nil = top level: notebooks in no live folder.
    public func notebooks(inFolder folderID: Folder.ID?) -> [NotebookSummary] { notebookLists.byFolder[folderID] ?? [] }

    public func notebookCount(inFolder folderID: Folder.ID?) -> Int { notebooks(inFolder: folderID).count }

    public func notebookCount(withTag tagID: Tag.ID) -> Int { notebookLists.tagCounts[tagID] ?? 0 }

    // MARK: Load

    /// If library.json can't be read, notebooks still load (so they stay reachable at the top level),
    /// folder/tag writes are refused, and the library error is thrown at the end.
    public func load() throws {
        try FileManager.default.createDirectory(at: Layout.notebooksDir(rootURL), withIntermediateDirectories: true)
        settings = LibrarySettings.read(root: rootURL)
        trashSightings = nil

        libraryLoaded = false
        stoppedOnlyAtLibraryFile = false
        library = LibraryFile()
        libraryProblem = nil
        damagedNotebookIDs = []
        var libraryError: Error?
        do { try readLibrary() } catch {
            libraryError = error
            if case StorageError.corruptFile = error { libraryProblem = .damaged } else { libraryProblem = .unavailable }
        }

        // Single POSIX directory scan: sweeps crash staging folders AND collects all `<uuid>.margin` package IDs
        // without allocating thousands of Foundation URL objects.
        let list = readPurged()
        purged = list ?? [:]
        purgeListUnreadable = list == nil

        let packageIDs = try scanNotebooksDirectory()
        let saved = LibraryIndex.read(indexURL)
        if let index = saved.index, Set(index.notebooks.map(\.id)).union(index.unreadable) == packageIDs {
            summaries = Dictionary(index.notebooks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // Retry unreadable packages: an app update or a sync repair may have made them readable.
            unreadableNotebookIDs = index.unreadable.filter { id in
                do {
                    summaries[id] = NotebookSummary(try Layout.readNotebook(Layout.package(rootURL, id)))
                    return false
                } catch {
                    noteDamage(id, error)
                    return true
                }
            }
            if unreadableNotebookIDs.count != index.unreadable.count { saveIndex() }
            lastLoadUsedIndex = true
        } else {
            rebuildIndex(packageIDs, opened: saved.opened)
            lastLoadUsedIndex = false
        }
        contentVersion &+= 1
        finishInterruptedPurges(packageIDs)
        if let libraryError { stoppedOnlyAtLibraryFile = true; throw libraryError }
    }

    var libraryURL: URL { rootURL.appending(path: "library.json") }

    /// Takes folders, tags and smart folders from library.json; no file means none yet. Throws, changing nothing, when
    /// the file can't be read: `corruptFile` only when it is really damaged.
    func readLibrary() throws {
        if let data = try Layout.readIfExists(libraryURL) {
            struct VersionProbe: Decodable { var version: Int }
            let version = try Layout.decodeVersion(VersionProbe.self, data, from: libraryURL).version
            guard version == LibraryFile.currentVersion else {
                throw StorageError.unsupportedFormatVersion(found: version, supported: LibraryFile.currentVersion)
            }
            library = try Layout.decode(LibraryFile.self, data, from: libraryURL)
        }
        libraryLoaded = true
    }

    private var indexURL: URL { rootURL.appending(path: "index.bin") }

    /// Single-pass POSIX `opendir`/`readdir` over `Notebooks/` (~20x faster than `FileManager.contentsOfDirectory`
    /// at 2,000+ packages because it avoids allocating thousands of Foundation `URL` objects).
    private func scanNotebooksDirectory() throws -> Set<UUID> {
        let dirURL = Layout.notebooksDir(rootURL)
        guard let dir = opendir(dirURL.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: dirURL.path])
        }
        defer { closedir(dir) }
        var ids: Set<UUID> = []
        ids.reserveCapacity(64)
        let extSuffix = ".\(Layout.packageExtension)"
        let extCount = extSuffix.utf8.count
        while let ent = readdir(dir) {
            let nameLen = Int(ent.pointee.d_namlen)
            guard nameLen > 0 else { continue }
            let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: nameLen + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if Layout.stagingPrefixes.contains(where: name.hasPrefix) {
                try? FileManager.default.removeItem(at: dirURL.appending(path: name))
                continue
            }
            // Fast check: UUID string is 36 ASCII chars + ".margin" (7 chars) = 43 bytes.
            if nameLen == 36 + extCount && name.hasSuffix(extSuffix) {
                let stem = String(name.dropLast(extCount))
                if let uuid = UUID(uuidString: stem) {
                    ids.insert(uuid)
                }
            }
        }
        return ids
    }

    /// `opened`: the dates in the index being replaced. Empty if it is gone: then a notebook that was only read since
    /// its last save has the date of the opening before that save.
    private func rebuildIndex(_ ids: Set<UUID>, opened: [UUID: Date]) {
        summaries = [:]
        unreadableNotebookIDs = []
        for id in ids {
            do {
                summaries[id] = Self.summary(try Layout.readNotebook(Layout.package(rootURL, id)), opened: opened[id])
            } catch {
                unreadableNotebookIDs.append(id)
                noteDamage(id, error)
            }
        }
        saveIndex()
    }

    /// Opening a notebook writes the date only to the index (`touchRecency`), so notebook.json can hold an older one.
    /// The newer one counts, or a change to a closed notebook would move it back in Recents.
    private static func summary(_ notebook: Notebook, opened: Date?) -> NotebookSummary {
        var s = NotebookSummary(notebook)
        if let opened { s.lastOpenedAt = max(opened, s.lastOpenedAt ?? opened) }
        return s
    }

    /// The index is a cache: a failed write only costs a rebuild on next launch.
    func saveIndex() {
        guard deferIndexWrites == 0 else { indexDirty = true; return }
        indexWrite()()
    }

    /// Opening a notebook only changes its date, and must not wait for the index.
    private func saveIndexInBackground() {
        guard deferIndexWrites == 0 else { indexDirty = true; return }
        Task.detached(priority: .utility, operation: indexWrite())
    }

    /// Writes the index as it is now, whenever that runs. `IndexWriter` skips it once a newer one is written.
    private func indexWrite() -> @Sendable () -> Void {
        indexGeneration &+= 1
        let index = LibraryIndex(notebooks: Array(summariesOnDisk.values), unreadable: unreadableNotebookIDs)
        return { [indexWriter, indexURL, indexGeneration] in
            try? indexWriter.write(index, to: indexURL, generation: indexGeneration)
        }
    }

    /// Loops over notebooks (deleteTag, deleteFolder) write the index once, at the end, instead of per notebook.
    func withOneIndexWrite(_ body: () throws -> Void) rethrows {
        deferIndexWrites += 1
        defer {
            deferIndexWrites -= 1
            if deferIndexWrites == 0, indexDirty { indexDirty = false; saveIndex() }
        }
        try body()
    }

    private func didSaveInBackground(_ notebook: Notebook) async {
        guard let old = summaries[notebook.id] else { return } // A purged document cannot reappear.
        if let deletedAt = notebook.deletedAt { trashSeen(notebook.id, deletedAt: deletedAt) }
        savedSummaries[notebook.id] = nil
        summaries[notebook.id] = Self.summary(notebook, opened: old.lastOpenedAt)
        contentVersion &+= 1
        await Task.detached(priority: .utility, operation: indexWrite()).value
    }

    /// Called before any folder/tag change, so memory never runs ahead of a library we refuse to write.
    func requireLibrary() throws {
        guard libraryLoaded else { throw StorageError.libraryNotLoaded }
    }

    func saveLibrary() throws {
        try requireLibrary()
        try Layout.write(library, to: libraryURL)
    }

    /// Changes and saves this device's settings. Memory changes only after the file is written.
    public func updateSettings(_ change: (inout LibrarySettings) -> Void) throws {
        var s = settings
        change(&s)
        guard s != settings else { return }
        try s.write(root: rootURL)
        settings = s
    }

    // MARK: Notebooks

    @discardableResult
    public func createNotebook(
        title: String,
        paper: PaperStyle = .blank,
        pageSize: PageSize = .a4,
        coverColor: ColorRGBA,
        folderID: Folder.ID? = nil,
        createdAt: Date = .now
    ) throws -> NotebookSummary {
        var notebook = Notebook(title: title, defaultPageSize: pageSize, defaultPaper: paper, coverColor: coverColor, createdAt: createdAt)
        if let folderID { notebook.folderIDs = [folderID] }
        notebook.addPage()
        notebook.modifiedAt = createdAt
        sync.didCreate(&notebook)
        try sync.persist()
        let package = Layout.package(rootURL, notebook.id)
        try Layout.createPackage(package)
        try Layout.write(notebook, to: Layout.notebookFile(package))
        didSave(notebook)
        return summaries[notebook.id]!
    }

    /// Creates a notebook with one page per PDF page, sized to the page's crop box (with /Rotate).
    /// The PDF bytes are stored once, unchanged, as an asset. Only page dictionaries are read; nothing is
    /// rendered. Bad or password-locked data throws `PDFError` and leaves nothing behind.
    /// For small PDFs already in memory: it hashes and writes on the main actor. Picked files go through `importPDF(at:)`.
    @discardableResult
    public func importPDF(data: Data, title: String, folderID: Folder.ID? = nil) throws -> NotebookSummary {
        let sizes = try PDFSupport.pageSizes(data)
        let staging = Layout.staging(rootURL, ".import-", UUID())
        do {
            try Layout.createPackage(staging)
            let pdf = PreparedPDF(asset: try Layout.stageAsset(data, kind: .pdf, in: staging), sizes: sizes)
            return try movePDFIntoPlace(pdf, from: staging, title: title, folderID: folderID)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// `importPDF(data:)` for a picked file of any size: it is copied, hashed and parsed off the main actor, a piece
    /// at a time. Task cancellation stops it at the next piece; a cancel or an error leaves nothing behind.
    /// If the folder was deleted meanwhile, the notebook lands at the top level.
    @discardableResult
    public func importPDF(at url: URL, title: String, folderID: Folder.ID? = nil) async throws -> NotebookSummary {
        let staging = Layout.staging(rootURL, ".import-", UUID())
        do {
            try Layout.createPackage(staging)
            let pdf = try await PreparedPDF.read(url, into: staging)
            // The commit point: nothing suspends between this check and the rename.
            try Task.checkCancellation()
            return try movePDFIntoPlace(pdf, from: staging, title: title, folderID: folderID)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private func movePDFIntoPlace(_ pdf: PreparedPDF, from staging: URL, title: String, folderID: Folder.ID?) throws -> NotebookSummary {
        var notebook = Notebook(title: title, defaultPageSize: pdf.sizes[0])
        if let folderID, folder(for: folderID) != nil { notebook.folderIDs = [folderID] }
        for page in pdf.pages() { notebook.insertPage(page) }
        try pdf.asset.commit()
        sync.didCreate(&notebook)
        do {
            try sync.persist()
            try Layout.write(notebook, to: Layout.notebookFile(staging))
            try FileManager.default.moveItem(at: staging, to: Layout.package(rootURL, notebook.id))
        } catch {
            // No other device ever saw it: its records must not be sent as deletions.
            sync.clearPending(Set(sync.pending.filter { $0.zone == RecordKey.zone(notebook.id) }))
            try? sync.persist()
            throw error
        }
        didSave(notebook)
        return summaries[notebook.id]!
    }

    /// Returns the already-open document if there is one, so two views never edit diverging copies.
    /// The store keeps a document alive while it has anything unwritten, so dropping it early loses nothing;
    /// call `saveAll()` when the app backgrounds.
    /// `touch: false` (sync ingest) leaves lastOpenedAt alone.
    public func openNotebook(_ id: UUID, touch: Bool = true) throws -> NotebookDocument {
        if let doc = openDocs[id]?.doc {
            // The app may have closed it: the store kept it only for its unwritten changes.
            if touch, unsavedDocs[id] != nil { doc.noteOpened(at: touchRecency(id)) }
            return doc
        }
        guard summaries[id] != nil else { throw StorageError.notebookNotFound(id) }
        let package = Layout.package(rootURL, id)
        var notebook: Notebook
        do { notebook = try Layout.readNotebook(package) } catch { noteDamage(id, error); throw error }
        if touch { notebook.lastOpenedAt = touchRecency(id) }
        let doc = NotebookDocument(packageURL: package, notebook: notebook,
                                   onSave: { [weak self] in self?.didSave($0) },
                                   onBackgroundSave: { [weak self] in await self?.didSaveInBackground($0) },
                                   onUnwrittenChange: { [weak self] doc in
                                       self?.unsavedDocs[id] = doc.isUnwritten ? doc : nil
                                   })
        doc.tracker = sync
        doc.startLoadingUndo()   // undo.json, off the main actor; opening doesn't wait for it
        openDocs[id] = WeakDocument(doc: doc)
        let tempAge = assetTempAge
        Task.detached(priority: .utility) { Layout.sweepStaleAssetTemps(in: package, olderThan: tempAge) }
        return doc
    }

    /// Keeps `lastOpenedAt` in the index (written off-main) without blocking main on a full notebook.json rewrite.
    /// When the document later saves, notebook.json persists it too.
    private func touchRecency(_ id: UUID) -> Date {
        let now = Date.now
        if var s = summaries[id] {
            s.lastOpenedAt = now
            summaries[id] = s
            savedSummaries[id]?.lastOpenedAt = now
            saveIndexInBackground()
        }
        return now
    }

    /// A notebook's package folder and its assets folder (an asset is `assetsURL/<assetID>`), for readers off the
    /// main actor that never open the document.
    nonisolated public static func packageURL(rootURL: URL, notebookID: UUID) -> URL { Layout.package(rootURL, notebookID) }
    nonisolated public static func assetsURL(rootURL: URL, notebookID: UUID) -> URL {
        Layout.assetsDir(Layout.package(rootURL, notebookID))
    }
    /// The notebook's saved notebook.json (pages, bookmarks, title) without opening it. Call from a worker.
    nonisolated public static func savedNotebook(rootURL: URL, notebookID: UUID) throws -> Notebook {
        try Layout.readNotebook(Layout.package(rootURL, notebookID))
    }

    /// Thumbnail-only read: never opens a document, updates recency, or writes a cache.
    /// Call from a worker. Open editors should render their in-memory content instead.
    nonisolated public static func firstPageSnapshot(rootURL: URL, notebookID: UUID) throws -> (page: PageInfo, content: PageContent)? {
        try pageSnapshot(nil, rootURL: rootURL, notebookID: notebookID)
    }

    /// The same for any page, as it was last saved; nil when the page is gone. No `pageID`: the first page.
    nonisolated public static func pageSnapshot(_ pageID: UUID?, rootURL: URL, notebookID: UUID) throws -> (page: PageInfo, content: PageContent)? {
        let package = Layout.package(rootURL, notebookID)
        let notebook = try Layout.readNotebook(package)
        guard let page = pageID == nil ? notebook.pages.first : notebook.pages.first(where: { $0.id == pageID }) else { return nil }
        return (page, try NotebookDocument.readContent(at: Layout.pageFile(package, page.id), pageID: page.id))
    }

    /// Saves every open document. Tries all of them and rethrows the first error.
    public func saveAll() throws {
        var firstError: Error?
        for doc in openDocs.values.compactMap(\.doc) {
            doc.checkpoint()   // a version of every page changed since its last one
            do { try doc.save() } catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
    }

    /// "Date Modified" is about the pages: a new name doesn't move an old notebook to the top (UX-087).
    public func renameNotebook(_ id: UUID, to title: String) throws {
        try updateNotebook(id) { $0.title = title }
    }

    public func setFavorite(_ id: UUID, _ isFavorite: Bool) throws {
        try updateNotebook(id) { $0.isFavorite = isFavorite }
    }

    /// Empty set = top level.
    public func moveNotebook(_ id: UUID, toFolders folderIDs: Set<Folder.ID>) throws {
        try updateNotebook(id) { $0.folderIDs = folderIDs }
    }

    public func setTags(_ id: UUID, _ tagIDs: Set<Tag.ID>) throws {
        try updateNotebook(id) { $0.tagIDs = tagIDs }
    }

    public func trashNotebook(_ id: UUID) throws {
        try updateNotebook(id) { $0.deletedAt = .now }
    }

    public func restoreNotebook(_ id: UUID) throws {
        try updateNotebook(id) { $0.deletedAt = nil }
    }

    /// Metadata changes go through the open document when there is one, so its next save can't undo them.
    ///
    /// Saving that document here would also write its unsaved pages, or wait for a save that is running, and dense pages
    /// make that a visible freeze. So then it is saved in the background (THE-39). The library shows the change at once:
    /// the next one builds on it (a second tag, a second tap on the star).
    func updateNotebook(_ id: UUID, _ change: (inout Notebook) -> Void) throws {
        if let doc = openDocs[id]?.doc {
            let slow = doc.isUnwritten || doc.isSaving
            doc.updateMetadata(change)
            if slow, let shown = summaries[id], saveSoon?(doc) == true {
                if savedSummaries[id] == nil { savedSummaries[id] = shown }
                summaries[id] = Self.summary(doc.notebook, opened: shown.lastOpenedAt)
                return
            }
            try doc.save()
        } else {
            let package = Layout.package(rootURL, id)
            var notebook = try Layout.readNotebook(package)
            let before = notebook
            change(&notebook)
            guard notebook != before else { return }   // e.g. setPageTags on a page that is gone
            sync.didChangeClosed(before: before, after: &notebook)
            try sync.persist()
            try Layout.write(notebook, to: Layout.notebookFile(package))
            didSave(notebook)
        }
    }

    func didSave(_ notebook: Notebook) {
        if let deletedAt = notebook.deletedAt { trashSeen(notebook.id, deletedAt: deletedAt) }
        savedSummaries[notebook.id] = nil
        summaries[notebook.id] = Self.summary(notebook, opened: summaries[notebook.id]?.lastOpenedAt)
        contentVersion &+= 1
        saveIndex()
    }

    func didRemoveSummary(_ id: UUID) {
        summaries[id] = nil
        savedSummaries[id] = nil
        unreadableNotebookIDs.removeAll { $0 == id }
        damagedNotebookIDs.remove(id)
        contentVersion &+= 1
        saveIndex()
    }

    /// The open document for `id`, if any. Never opens one.
    func openDocument(_ id: UUID) -> NotebookDocument? { openDocs[id]?.doc }

    // MARK: Folders

    /// Independent copy of live pages and their assets, recordings and flashcards (with their schedules).
    /// Page/element/link/recording/card ids and sync history are new. Every page keeps its tags, links and bookmark; links
    /// within the notebook go to the copy's pages. `recovering` (a purge met work its purger never saw, ADR-015):
    /// trashed pages come too, after the live ones.
    /// An asset file that is missing is skipped then, so it can't hold the purge forever.
    @discardableResult
    public func duplicateNotebook(_ id: UUID, title: String? = nil, recovering: Bool = false) throws -> NotebookSummary {
        let source = try openNotebook(id, touch: false)
        let original = source.notebook
        var copy = Notebook(title: title ?? original.title + " Copy", defaultPageSize: original.defaultPageSize,
                            defaultPaper: original.defaultPaper, coverColor: original.coverColor)
        copy.folderIDs = original.folderIDs
        copy.tagIDs = original.tagIDs
        let pages = original.pages + (recovering ? original.sync?.trashedPages ?? [] : [])
        for page in pages {
            var info = NotebookDocument.copyInfo(page)
            info.bookmark = page.bookmark
            copy.insertPage(info)
        }
        let pageIDs = Dictionary(zip(pages.map(\.id), copy.pages.map(\.id)), uniquingKeysWith: { a, _ in a })
        for var page in copy.pages where !page.links.isEmpty {
            for i in page.links.indices where page.links[i].target.notebookID == id {
                let target = page.links[i].target
                if let to = target.pageID, pageIDs[to] == nil { continue }   // a page in the original's trash
                page.links[i].target = LinkTarget(notebookID: copy.id, pageID: target.pageID.flatMap { pageIDs[$0] }, rect: target.rect)
            }
            copy.updatePage(page)
        }
        let staging = Layout.staging(rootURL, ".duplicate-", copy.id)
        do {
            try Layout.createPackage(staging)
            let audio: [RecordingState] = try sidecar(id)
            let deck: [CardState] = try sidecar(id)
            for item in audio { sync.observe(item.maxStamp) }
            for item in deck { sync.observe(item.maxStamp) }
            sync.didCreate(&copy)
            let h = sync.tick()
            try sync.persist()
            let doc = try stagedDocument(copy, in: staging)
            var copiedAssets = Set<String>(), unsaved = 0
            func copyAsset(_ asset: String) throws {
                if recovering, !FileManager.default.fileExists(atPath: source.assetURL(asset).path) { return }
                let target = doc.assetURL(asset)
                try FileManager.default.copyItem(at: source.assetURL(asset), to: target)
                // On the disk before a purge deletes the original (ADR-033).
                let handle = try FileHandle(forReadingFrom: target)
                defer { try? handle.close() }
                try handle.synchronize()
            }
            for (page, target) in zip(pages, copy.pages) {
                let elements = try source.loadContent(page.id, allowUnlisted: true).elements.map { $0.withNewID() }
                var assets = elements.compactMap { element -> String? in
                    if case .image(let image) = element { return image.assetID }; return nil
                }
                if let pdf = page.pdfBacking { assets.append(pdf.assetID) }
                for asset in assets where copiedAssets.insert(asset).inserted {
                    try copyAsset(asset)
                }
                try doc.apply(.add(elements), to: target.id)
                // Every save writes the whole page list, so not after each page; but a long notebook must not be all in memory.
                unsaved += elements.count
                if unsaved >= 5000 {
                    try doc.save()
                    doc.trimCache(keeping: [])
                    unsaved = 0
                }
            }
            try doc.save()
            doc.trimCache(keeping: [])
            // Live recordings and cards come along with new ids. Strokes keep `startedAt`, so replay still lines up.
            let recordings = RecordingState.live(audio).map { r in
                RecordingState(recording: AudioRecording(assetID: r.assetID, startedAt: r.startedAt, duration: r.duration, pauses: r.pauses ?? [], title: r.title))
            }
            for r in recordings where copiedAssets.insert(r.recording.assetID).inserted {
                try copyAsset(r.recording.assetID)
            }
            let cards = CardState.live(deck).map { old -> CardState in
                let from = old.card.source.flatMap { s in pageIDs[s.pageID].map { CardSource(pageID: $0, rect: s.rect) } }
                var state = CardState(card: Card(front: old.card.front, back: old.card.back, source: from,
                                                 createdAt: old.card.createdAt))
                state.review = old.review
                return state
            }
            try writeNewSidecar(recordings, stamp: h, of: copy.id, in: staging)
            try writeNewSidecar(cards, stamp: h, of: copy.id, in: staging)
            try place(doc)
        } catch {
            discardStaged(copy.id, in: staging)
            throw error
        }
        return summaries[copy.id]!
    }

    // MARK: Building a notebook in a staging folder (`Layout.staging`)

    /// Writes notebook.json there and opens the document. It must be out of the staging folder (`place`) or gone
    /// before anything else sees the notebook.
    func stagedDocument(_ notebook: Notebook, in staging: URL) throws -> NotebookDocument {
        try Layout.write(notebook, to: Layout.notebookFile(staging))
        let doc = NotebookDocument(packageURL: staging, notebook: notebook, onSave: { _ in })
        doc.tracker = sync
        return doc
    }

    /// The recordings or cards of a new notebook: pending (with the audio assets) before their file is written.
    func writeNewSidecar<Item: SidecarItem>(_ items: [Item], stamp h: Stamp, of id: UUID, in staging: URL) throws {
        guard !items.isEmpty else { return }
        var items = items
        for i in items.indices {
            items[i].stamp(h)
            sync.markPending(items[i].syncKeys(notebook: id))
        }
        try sync.persist()
        try Sidecar.write(items, to: staging)
    }

    /// The commit point: one rename puts the whole notebook in the library.
    func place(_ staged: NotebookDocument) throws {
        try FileManager.default.moveItem(at: staged.packageURL, to: Layout.package(rootURL, staged.notebook.id))
        didSave(staged.notebook)
    }

    /// After a failure: no file and no pending record of the notebook stays.
    func discardStaged(_ id: UUID, in staging: URL) {
        try? FileManager.default.removeItem(at: staging)
        sync.clearPending(Set(sync.pending.filter { $0.zone == RecordKey.zone(id) }))
        try? sync.persist()
    }

    @discardableResult
    public func createFolder(name: String, parent: Folder.ID? = nil, color: ColorRGBA? = nil, symbol: String? = nil) throws -> Folder {
        let folder = Folder(name: name, parentID: parent, color: color, symbol: symbol)
        try changeLibrary { allFolders.append(folder) }
        return folder
    }

    public func renameFolder(_ id: Folder.ID, to name: String) throws {
        try updateFolder(id) { $0.name = name }
    }

    public func setFolderAppearance(_ id: Folder.ID, color: ColorRGBA?, symbol: String?) throws {
        try updateFolder(id) { $0.color = color; $0.symbol = symbol }
    }

    /// No screen moves folders yet.
    func moveFolder(_ id: Folder.ID, into parent: Folder.ID?) throws {
        let byID = Dictionary(allFolders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard !Folder.wouldCreateCycle(moving: id, into: parent, folders: byID) else { throw StorageError.folderCycle }
        try updateFolder(id) { $0.parentID = parent }
    }

    /// Soft-deletes the folder and its subfolders. Notebooks in them go to the top level
    /// unless they are also in another folder.
    public func deleteFolder(_ id: Folder.ID) throws {
        var doomed: Set<Folder.ID> = [id]
        var grew = true
        while grew {
            let children = allFolders.filter { $0.deletedAt == nil && $0.parentID.map(doomed.contains) == true }.map(\.id)
            grew = !doomed.isSuperset(of: children)
            doomed.formUnion(children)
        }
        let now = Date.now
        try changeLibrary {
            for i in allFolders.indices where doomed.contains(allFolders[i].id) { allFolders[i].deletedAt = now }
        }
        try withOneIndexWrite {
            for s in summaries.values where !s.folderIDs.isDisjoint(with: doomed) {
                try updateNotebook(s.id) { $0.folderIDs.subtract(doomed) }
            }
        }
    }

    private func updateFolder(_ id: Folder.ID, _ change: (inout Folder) -> Void) throws {
        try update(id) { (folder: inout Folder) in
            change(&folder)
            folder.modifiedAt = .now
        }
    }

    // MARK: Tags

    /// Names are checked against live tags only: a deleted tag's name can be reused, under a new id.
    @discardableResult
    public func createTag(name: String, color: ColorRGBA? = nil) throws -> Tag {
        try requireLibrary()
        guard !Tag.isNameTaken(name, in: tags) else { throw StorageError.tagNameTaken(name) }
        let tag = Tag(name: name.trimmingCharacters(in: .whitespacesAndNewlines), color: color)
        try changeLibrary { allTags.append(tag) }
        return tag
    }

    public func renameTag(_ id: Tag.ID, to name: String) throws {
        try requireLibrary()
        guard !Tag.isNameTaken(name, in: tags, excluding: id) else { throw StorageError.tagNameTaken(name) }
        try update(id) { (tag: inout Tag) in tag.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Tombstones the tag, then strips it from every notebook and page the index knows about, through stamped
    /// writes, so the removal syncs per field. Not undoable (ADR-006). Trashed pages in notebooks the index doesn't
    /// flag keep the dead id, and a concurrent re-add elsewhere wins LWW: readers always ignore dead ids.
    public func deleteTag(_ id: Tag.ID) throws {
        try requireLibrary()
        guard allTags.contains(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        // Tombstone first: a crash below leaves only dead ids, which readers ignore.
        try update(id) { (tag: inout Tag) in tag.deletedAt = .now }
        let hit = currentSummaries.values.filter { $0.allTagIDs.contains(id) }.map(\.id)
        try withOneIndexWrite { for nb in hit { try updateNotebook(nb) { $0.removeTagEverywhere(id) } } }
    }

    /// Sets one page's own tags. Works on closed notebooks and on live or trashed pages; a no-op if the page is gone.
    /// Stamped and synced; not undoable. No screen uses it yet (an editor has `NotebookDocument.setTags`).
    func setPageTags(notebookID: UUID, pageID: PageInfo.ID, _ tagIDs: Set<Tag.ID>) throws {
        try updateNotebook(notebookID) { $0.updateAnyPage(pageID) { $0.tagIDs = tagIDs } }
    }

    /// Bookmarks one page (`title` "" = untitled) or clears its bookmark (nil), like `setPageTags`: works on closed
    /// notebooks and on live or trashed pages (a library search result's "Remove Bookmark"); a no-op if the page is
    /// gone or nothing changes. Stamped and synced (one register, never revives a trashed page, ADR-012); not
    /// undoable (use `NotebookDocument.setBookmark` in an editor).
    public func setBookmark(notebookID: UUID, pageID: PageInfo.ID, _ title: String?) throws {
        try updateNotebook(notebookID) { $0.updateAnyPage(pageID) { $0.bookmark = title } }
    }

    // MARK: Tag view, smart folders, links (ADR-010)

    /// Summaries with unsaved open documents laid on top, so a page tagged a second ago shows before the autosave.
    var currentSummaries: [UUID: NotebookSummary] {
        var s = summaries
        for (id, doc) in unsavedDocs where s[id] != nil { s[id] = NotebookSummary(doc.notebook) }   // a few docs, O(pages) each
        return s
    }

    /// Evaluates a query on the main actor. `search` answers `.text` rules (no index: they match nothing). For
    /// huge libraries or short text prefixes, call `LibraryQueryEvaluator.evaluate` off the main actor instead.
    public func matches(_ query: LibraryQuery, search: SearchIndex? = nil) throws -> LibraryMatches {
        try LibraryQueryEvaluator.evaluate(query, summaries: currentSummaries.values, folders: allFolders,
                                           liveTagIDs: Set(tags.map(\.id)), now: .now) { try search?.matchingPages(query: $0) }
    }

    @discardableResult
    public func createSmartFolder(name: String, query: LibraryQuery) throws -> SmartFolder {
        let folder = SmartFolder(name: name, query: query)
        try changeLibrary { allSmartFolders.append(folder) }
        return folder
    }

    /// nil leaves a field as it is. Bumps modifiedAt.
    public func updateSmartFolder(_ id: SmartFolder.ID, name: String? = nil, query: LibraryQuery? = nil) throws {
        try update(id) { (folder: inout SmartFolder) in
            if let name { folder.name = name }
            if let query { folder.query = query }
            folder.modifiedAt = .now
        }
    }

    /// Tombstone: stays in library.json, like folders.
    public func deleteSmartFolder(_ id: SmartFolder.ID) throws {
        try update(id) { (folder: inout SmartFolder) in
            folder.deletedAt = .now
            folder.modifiedAt = folder.deletedAt!
        }
    }

    /// Live pages of live notebooks that link to this notebook (any page, or `page` only), newest modified
    /// notebook first, then page order.
    public func backlinks(to notebookID: UUID, page pageID: PageInfo.ID? = nil) -> [Backlink] {
        currentSummaries.values.filter { $0.deletedAt == nil }
            .sorted { $0.modifiedAt != $1.modifiedAt ? $0.modifiedAt > $1.modifiedAt : UUID.precedes($0.id, $1.id) }
            .flatMap { s in
                s.annotatedPages.flatMap { p in
                    p.links.filter { $0.target.notebookID == notebookID && (pageID == nil || $0.target.pageID == pageID) }
                        .map { Backlink(notebookID: s.id, pageID: p.pageID, pageIndex: p.index, link: $0) }
                }
            }
    }

    /// What a link target resolves to now. A page target reads the target's notebook.json off the main actor when
    /// the notebook isn't open (one file, ~6 ms at 500 pages).
    public func state(of target: LinkTarget) async -> LinkState {
        let nb = target.notebookID
        let absent: LinkState = sync.fetchUnderway ? .notSynced : .notFound
        if unreadableNotebookIDs.contains(nb) { return .unreadable }
        if purged[nb] != nil { return .purged }
        guard let saved = summaries[nb] else { return absent }   // one lookup: no copy of every summary
        let s = unsavedDocs[nb].map { NotebookSummary($0.notebook) } ?? saved
        if s.deletedAt != nil { return .notebookTrashed }
        guard let page = target.pageID else { return .ok(pageIndex: nil) }
        let n: Notebook
        if let open = openDocs[nb]?.doc?.notebook { n = open } else {
            let url = Layout.package(rootURL, nb)
            guard let read = await Task.detached(operation: { try? Layout.readNotebook(url) }).value else { return .unreadable }
            n = read
        }
        if let i = n.pages.firstIndex(where: { $0.id == page }) { return .ok(pageIndex: i) }
        return n.sync?.pages[page] != nil ? .pageTrashed : absent
    }
}
