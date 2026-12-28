import Foundation
import Synchronization

// B7 (restore from backup) logic for package P8e. Views call this; the texts live in
// `SyncStates.swift`.

// MARK: - B7: backup and restore

/// One backup in the B7 sheet: when it was made and how big it is. A backup is a folder of `.marginexport` bundles
/// (the open format, ADR-011) plus a small `manifest.json`.
public struct BackupEntry: Identifiable, Equatable, Sendable {
    /// Folder name under the backup location.
    public let id: String
    public let date: Date
    public let documents: Int
    public let folders: Int
    public let bytes: Int64
    /// Documents that couldn't be backed up, and pages that are blank in the backup, in words. Empty: all is in it.
    public var problems: [String] = []
    public var folderName: String { id }

    init(folder: String, _ manifest: BackupStore.Manifest) {
        id = folder
        date = manifest.madeAt
        documents = manifest.documents
        folders = manifest.folders
        bytes = manifest.bytes
        problems = manifest.problems ?? []
    }
}

/// Writes and reads labelled backups (`<backup location>/<folder>/manifest.json` + the exported bundles). Restoring
/// copies into a new folder "Restored <date>"; nothing in the library is replaced or deleted.
public enum BackupStore {
    struct Manifest: Codable, Equatable, Sendable {
        var version = 1
        var bundleNames: [String]?
        var madeAt: Date
        var documents: Int
        var folders: Int
        var bytes: Int64
        /// The device whose automatic backup this is; `prune` touches no other.
        var device: String?
        /// The name the folder was given: one the user renamed or copied is theirs to keep.
        var folderName: String?
        /// `BackupEntry.problems`; missing when everything is in it.
        var problems: [String]?
    }

    /// The library's folders and tags, in a file of its own: without it, or if it is damaged, the documents still restore.
    struct Organisation: Codable, Sendable {
        var folders: [Folder]
        var tags: [Tag]
        /// Bundle name → the folders the document is in.
        var places: [String: [Folder.ID]] = [:]
    }
    static let organisationName = "organisation.json"

    public enum BackupError: Error, Equatable, Sendable {
        case noDocuments
        /// Every document failed.
        case nothingReadable
        case notADirectory
    }

    public static let manifestName = "manifest.json"

    /// Every backup in `location`, newest first. A folder counts when it holds a `manifest.json`.
    public static func list(in location: URL) -> [BackupEntry] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: location, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var out: [BackupEntry] = []
        for url in urls where url.hasDirectoryPath {
            let folder = url.lastPathComponent
            guard let data = try? Data(contentsOf: url.appending(path: manifestName)),
                  let m = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
            out.append(BackupEntry(folder: folder, m))
        }
        return out.sorted { $0.date > $1.date }
    }

    /// Writes a backup of every live notebook into `location/<name>` (exports each as a `.marginexport` folder and
    /// writes the manifest). Returns the new entry. Existing backups are never overwritten.
    ///
    /// It is built in a hidden folder and gets its name with one rename at the end, so an error, a cancel, a pulled disk
    /// or a crash never leaves something that looks like a backup; `device` lets the next run clear such a leftover.
    /// A document that can't be read doesn't stop the others: it is named in `BackupEntry.problems`, like one the library
    /// couldn't open at all and a PDF, image or recording that isn't on this device. A place that can't be written stops
    /// it. All reading and writing is off the main actor.
    @MainActor
    @discardableResult
    public static func make(from library: LibraryStore, at location: URL, now: Date = .now, calendar: Calendar = .current,
                            device: String? = nil, progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> BackupEntry {
        let notebooks = library.notebooks
        let unopened = library.damagedNotebookIDs.union(library.unreadableNotebookIDs).subtracting(notebooks.map(\.id))
        guard !notebooks.isEmpty else { throw unopened.isEmpty ? BackupError.noDocuments : .nothingReadable }
        let staging = try await openStaging(in: location, device: device)
        do {
            var bundleNames: [String] = [], problems: [String] = []
            var organisation = Organisation(folders: library.folders, tags: library.tags)
            if library.libraryProblem != nil {   // `folders` and `tags` are empty then, and no document's tags have names
                problems.append("Your folders and tags couldn’t be read, so they aren’t in the backup.")
            }
            if !unopened.isEmpty {
                problems.append(unopened.count == 1 ? "1 damaged document isn’t in the backup." : "\(unopened.count) damaged documents aren’t in the backup.")
            }
            for (i, summary) in notebooks.enumerated() {
                try Task.checkCancellation()
                try await checkSpace(staging)
                do {
                    let source = try await library.savedExportSource(summary.id)
                    let unreadable = Mutex<[Int]>([])
                    let url = try await NotebookExporter.exportBundle(source, into: staging, exportedAt: now,
                                                                      onUnreadablePage: { n in unreadable.withLock { $0.append(n) } })
                    bundleNames.append(url.lastPathComponent)
                    organisation.places[url.lastPathComponent] = source.notebook.folderIDs.sorted(by: UUID.precedes)
                    let pages = unreadable.withLock { $0.map(String.init).joined(separator: ", ") }
                    if try await lacksFiles(url) {
                        problems.append("“\(summary.title)”: a PDF, image or recording isn’t on this device, so it isn’t in the backup.")
                    }
                    if !pages.isEmpty { problems.append("“\(summary.title)”: these pages couldn’t be read and are blank: \(pages).") }
                } catch is CancellationError { throw CancellationError() }
                catch StorageError.notebookNotFound(_) {}   // deleted for good meanwhile
                catch {
                    guard await isWritable(staging, after: error) else { throw error }
                    problems.append("“\(summary.title)” couldn’t be backed up. \(error.localizedDescription)")
                }
                progress(i + 1, notebooks.count)
            }
            guard !bundleNames.isEmpty else { throw BackupError.nothingReadable }
            try Task.checkCancellation()
            var manifest = Manifest(madeAt: now, documents: bundleNames.count, folders: library.folders.count, bytes: 0)
            manifest.bundleNames = bundleNames
            manifest.device = device
            manifest.problems = problems.isEmpty ? nil : problems
            return try await finish(staging, manifest, organisation, in: location, named: "Backup " + SyncCopyTable.restoreFolderName(date: now, calendar: calendar))
        } catch {
            await remove(staging)
            throw error
        }
    }

    /// Deletes this device's oldest automatic backups in `location`, beyond the newest `keep`. These always stay: `made`,
    /// the one just written (whatever its date says), the newest one that lacks nothing, one the user renamed or copied,
    /// one made by hand or by another device, and anything else in the folder. Call it after a backup worked, never before.
    /// `async` and not main-actor isolated, so it runs on a worker thread.
    public static func prune(in location: URL, device: String, keep: Int, made: String) async {
        let own = list(in: location).filter { entry in
            let manifest = try? readManifest(location.appending(path: entry.folderName))
            return manifest?.device == device && manifest?.folderName == entry.folderName
        }
        let complete = own.first { $0.problems.isEmpty }?.id
        for old in own.dropFirst(max(1, keep)) where old.id != made && old.id != complete {
            await remove(location.appending(path: old.folderName))
        }
    }

    private static func readManifest(_ folder: URL) throws -> Manifest {
        try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appending(path: manifestName)))
    }

    /// Whether the folder was deleted: it is in a Trash, of the device, an external disk or iCloud Drive.
    public static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    private static func lacksFiles(_ bundle: URL) async throws -> Bool {
        try ExportFormat.readManifest(bundle).assets.contains { !$0.included }
    }

    private static let stagingPrefix = ".margin-backup-"

    /// The rest runs on a worker thread (`async`, not main-actor isolated): the folder may be on a slow disk or in iCloud.
    private static func openStaging(in location: URL, device: String?) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: location, withIntermediateDirectories: true)
        if let device {
            for name in (try? fm.contentsOfDirectory(atPath: location.path)) ?? [] where name.hasPrefix(stagingPrefix + device + "-") {
                try? fm.removeItem(at: location.appending(path: name))   // a backup that was cut off
            }
        }
        let staging = location.appending(path: "\(stagingPrefix)\(device ?? "")-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        return staging
    }

    /// Stops before the disk is full: on the iPad's own disk, the notes being written need that space.
    private static func checkSpace(_ folder: URL) async throws {
        #if canImport(Darwin)
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // An external disk says 0 for the first.
        let free = max(values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
        if free > 0, free < reservedSpace { throw CocoaError(.fileWriteOutOfSpace) }
        #endif
    }
    static let reservedSpace: Int64 = 500 << 20

    /// Whether one document's error was about that document: the folder still takes files, and the disk isn't full.
    private static func isWritable(_ staging: URL, after error: Error) async -> Bool {
        if let error = error as? CocoaError, error.code == .fileWriteOutOfSpace || error.code == .fileWriteVolumeReadOnly { return false }
        let probe = staging.appending(path: ".probe")
        defer { try? FileManager.default.removeItem(at: probe) }
        return (try? Data(count: 1 << 16).write(to: probe)) != nil
    }

    private static func finish(_ staging: URL, _ manifest: Manifest, _ organisation: Organisation, in location: URL, named base: String) async throws -> BackupEntry {
        let fm = FileManager.default
        var manifest = manifest
        try sortedJSON(organisation).write(to: staging.appending(path: organisationName), options: .atomic)
        manifest.bytes = directoryBytes(staging, fm: fm)
        for bundle in manifest.bundleNames ?? [] { _ = try ExportFormat.readManifest(staging.appending(path: bundle)) }   // really there
        var name = base, n = 2
        while fm.fileExists(atPath: location.appending(path: name).path) { name = "\(base) \(n)"; n += 1 }
        manifest.folderName = name
        try sortedJSON(manifest).write(to: staging.appending(path: manifestName), options: .atomic)
        try fm.moveItem(at: staging, to: location.appending(path: name, directoryHint: .isDirectory))
        return BackupEntry(folder: name, manifest)
    }

    private static func remove(_ folder: URL) async { try? FileManager.default.removeItem(at: folder) }

    private static func directoryBytes(_ url: URL, fm: FileManager) -> Int64 {
        guard let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// Makes a backup's folders again inside `parent`, and its tags that `library` doesn't have. Returns old id → new id.
    @MainActor
    private static func restoreFolders(_ organisation: Organisation, in parent: Folder.ID, of library: LibraryStore) throws -> [Folder.ID: Folder.ID] {
        for tag in organisation.tags where !Tag.isNameTaken(tag.name, in: library.tags) { _ = try library.createTag(name: tag.name, color: tag.color) }
        var made: [Folder.ID: Folder.ID] = [:], left = organisation.folders
        let known = Set(left.map(\.id))
        while !left.isEmpty {
            // Parents first. One whose parent isn't in the backup, or that is in a loop, goes to the top.
            var next = left.filter { folder in folder.parentID.map { made[$0] != nil || !known.contains($0) } ?? true }
            if next.isEmpty { next = [left[0]] }
            for folder in next {
                made[folder.id] = try library.createFolder(name: folder.name, parent: folder.parentID.flatMap { made[$0] } ?? parent,
                                                           color: folder.color, symbol: folder.symbol).id
            }
            left.removeAll { made[$0.id] != nil }
        }
        return made
    }

    /// Restores a backup's documents into a new folder "Restored <date>" in `library`, with the folders they were in. Each notebook is imported
    /// through `LibraryStore.importBundle` (new ids; nothing existing is replaced or deleted). Returns the folder
    /// name, how many notebooks were added and the names of bundles that failed to import (shown to the person).
    @MainActor
    public static func restore(_ entry: BackupEntry, from location: URL, into library: LibraryStore, now: Date = .now,
                               calendar: Calendar = .current, progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> (folder: String, restored: Int, failed: [String], warnings: [String]) {
        let source = location.appending(path: entry.id, directoryHint: .isDirectory)
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: source.appending(path: manifestName)))
        let available = items.filter { $0.pathExtension == "marginexport" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var failed: [String] = []
        var warnings: [String] = []
        let bundles: [URL]
        if let names = manifest.bundleNames {
            let expected = Set(names)
            guard expected.count == manifest.documents else { throw CocoaError(.fileReadCorruptFile) }
            bundles = available.filter { expected.contains($0.lastPathComponent) }
            failed = expected.subtracting(bundles.map(\.lastPathComponent)).sorted().map { "Missing document “\($0)”" }
            if available.count != bundles.count { warnings.append("Skipped unexpected documents.") }
        } else {
            // Older backups only recorded a count.
            guard available.count <= manifest.documents else { throw CocoaError(.fileReadCorruptFile) }
            bundles = available
            if bundles.count < manifest.documents { failed.append("Missing documents (\(manifest.documents - bundles.count))") }
        }
        let base = "Restored " + SyncCopyTable.restoreFolderName(date: now, calendar: calendar)
        let existing = Set(library.folders.map(\.name))
        let name = freeName(base, isTaken: existing.contains)
        let folder = try library.createFolder(name: name)
        // Missing in backups made before 24 Dec 2026.
        let organisation = try? JSONDecoder().decode(Organisation.self, from: Data(contentsOf: source.appending(path: organisationName)))
        if organisation == nil, items.contains(where: { $0.lastPathComponent == organisationName }) {
            warnings.append("The folders in this backup couldn’t be read, so every document is in one folder.")
        }
        let folders = try organisation.map { try restoreFolders($0, in: folder.id, of: library) } ?? [:]
        var restored = 0
        for (i, bundle) in bundles.enumerated() {
            try Task.checkCancellation()
            do {
                let result = try await library.importBundle(at: bundle, folderID: folder.id, salvage: true)
                restored += 1
                let places = (organisation?.places[bundle.lastPathComponent] ?? []).compactMap { folders[$0] }
                if !places.isEmpty {
                    do { try library.moveNotebook(result.notebook.id, toFolders: Set(places)) }
                    catch { warnings.append("“\(result.notebook.title)” is in “\(name)”, not in its own folder. \(error.localizedDescription)") }
                }
                if result.missingFiles > 0 {
                    warnings.append("\(bundle.lastPathComponent) — \(result.missingFiles == 1 ? "1 file is" : "\(result.missingFiles) files are") missing (a PDF, image or recording).")
                }
                for file in result.unreadableFiles {
                    let what = switch file {
                    case "cards.json": "its flashcards couldn’t be read and are missing."
                    case "audio.json": "its recordings couldn’t be read and are missing."
                    case "cards.json (part)": "some flashcards were damaged. Their words are back, but they may have lost their review date or their place on the page."
                    case "audio.json (part)": "some recordings were damaged. One may be missing, or not follow the handwriting."
                    default: "a PDF, image or recording is damaged in the backup."
                    }
                    warnings.append("\(bundle.lastPathComponent) — \(what)")
                }
                if !result.partialPages.isEmpty {
                    let pages = result.partialPages.map(String.init).joined(separator: ", ")
                    warnings.append("\(bundle.lastPathComponent) — damaged pages restored without the damaged parts: \(pages).")
                }
                if !result.unreadablePages.isEmpty {
                    let pages = result.unreadablePages.map(String.init).joined(separator: ", ")
                    warnings.append("\(bundle.lastPathComponent) — unreadable pages restored blank: \(pages).")
                }
            } catch is CancellationError { throw CancellationError() }
            catch { failed.append(bundle.deletingPathExtension().lastPathComponent) }
            progress(i + 1, bundles.count)
        }
        return (name, restored, failed, warnings)
    }
}
