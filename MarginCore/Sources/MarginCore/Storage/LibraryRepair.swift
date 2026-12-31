import Foundation

// Repairing a damaged library.json or notebook.json (ADR-032). Only after the user agreed, and only for a file that was
// read in full and isn't what Margin writes: `StorageError.corruptFile`. An I/O error or a newer version never counts.
//
// Order: the refetch mark, then a second name for the damaged file (`<name>.corrupt-<ms>.json`, never deleted), then one
// atomic write of the rebuilt file. The damaged file stays in place until that write, so after a crash at any step the
// file is either repaired or still damaged and can be repaired again.
//
// Sync: whatever the repair had to guess is stamped `Stamp.zero`, so the server's copy and every real edit win over it.
// Nothing is ever marked deleted. Nothing is sent until everything was fetched again (`SyncTracker.needsRefetch`).

/// Why folders and tags can't be shown or changed.
public enum LibraryProblem: Sendable {
    /// library.json is damaged: `LibraryStore.repairLibrary()`.
    case damaged
    /// It can't be read right now, or another version of Margin wrote it. Never offer a repair.
    case unavailable

    public var message: String {
        switch self {
        case .damaged: "The list of your folders and tags is damaged and couldn't be read. It was left unchanged."
        case .unavailable: StorageError.libraryNotLoaded.localizedDescription
        }
    }
}

public struct LibraryRepair: Equatable, Sendable {
    /// Folders and tags notebooks still use, but whose names are gone.
    var renamed = 0
    /// Part of the damaged file couldn't be read.
    public var incomplete = false

    public var message: String {
        var text = "Your folders and tags were repaired."
        if renamed > 0 { text += " Some lost their names. Look for “Recovered Folder” and “Recovered Tag”." }
        else if incomplete { text += " Some may be missing." }
        return text
    }
}

public struct NotebookRepair: Equatable, Sendable {
    public var title = ""
    /// Pages whose own file is damaged too. They are still listed, and their files stay as they are.
    public var unreadablePages = 0
    /// The list of pages wasn't complete: the order or a page's size is a guess, and deleted pages may be back.
    var guessedPages = false

    public static func message(_ repairs: [NotebookRepair]) -> String {
        var text = repairs.count == 1 ? "“\(repairs[0].title)” was repaired." : "\(repairs.count) notebooks were repaired."
        switch repairs.reduce(0, { $0 + $1.unreadablePages }) {
        case 0: break
        case 1: text += " 1 page is damaged and couldn't be read. Its file was kept."
        case let n: text += " \(n) pages are damaged and couldn't be read. Their files were kept."
        }
        if repairs.contains(where: \.guessedPages) { text += " Check the order of the pages. Deleted pages may be back." }
        return text
    }
}

/// A notebook that couldn't be read, with what its files still tell about it.
public struct UnreadableNotebook: Equatable, Identifiable, Sendable {
    public let id: UUID
    /// nil when the name is gone too.
    public let title: String?
    /// Its last change, or when its file was last written.
    public let changedAt: Date?
    /// Damaged: `LibraryStore.repairNotebook`. Not when it can't be read right now, or is from a newer Margin.
    public let isRepairable: Bool

    /// "“Biology” · Dec 20, 2026", one line each. More than `limit` end in "and 3 more".
    public static func names(_ notebooks: [UnreadableNotebook], limit: Int = 5) -> [String] {
        // "and 1 more" would take the line its name can have.
        let shown = notebooks.count <= limit + 1 ? notebooks[...] : notebooks.prefix(limit)
        let lines = shown.map { notebook in
            [notebook.title.map { "“\($0)”" } ?? "A notebook without a name",
             notebook.changedAt?.formatted(date: .abbreviated, time: .omitted)].compactMap(\.self).joined(separator: " · ")
        }
        return lines + (shown.count < notebooks.count ? ["and \(notebooks.count - shown.count) more"] : [])
    }
}

/// What one Repair covers, and the question before it: the folders and tags, damaged notebooks, or both.
public struct RepairOffer: Equatable, Sendable {
    public let library: Bool
    public let notebooks: [UnreadableNotebook]

    public init(library: Bool, notebooks: [UnreadableNotebook]) {
        self.library = library
        self.notebooks = notebooks
    }

    public var isEmpty: Bool { !library && notebooks.isEmpty }

    public var title: String {
        let name = notebooks.count == 1 ? notebooks[0].title.map { "“\($0)”" } : nil
        let count = notebooks.count == 1 ? "1 notebook" : "\(notebooks.count) notebooks"
        if library { return notebooks.isEmpty ? "Repair your folders and tags?" : "Repair your folders, tags and \(name ?? count)?" }
        return "Repair \(name ?? (notebooks.count == 1 ? "this notebook" : count))?"
    }

    public var message: String {
        if notebooks.isEmpty {
            return "Margin rebuilds them from what it can still read and from your notebooks. Some names may be lost. Your notebooks aren't changed, and the damaged file is kept."
        }
        let names = notebooks.count > 1 ? UnreadableNotebook.names(notebooks).joined(separator: "\n") + "\n\n" : ""
        if library {
            return names + "Margin rebuilds them from what it can still read. Some names, page order or sizes may be lost, and deleted pages may come back. The damaged files are kept, and so are pages that can't be read."
        }
        return names + (notebooks.count == 1
            ? "Margin rebuilds the notebook from its pages. Page order, sizes or the title may be lost, and deleted pages may come back. The damaged file is kept, and so are pages that can't be read."
            : "Margin rebuilds each notebook from its pages. Page order, sizes or titles may be lost, and deleted pages may come back. The damaged files are kept, and so are pages that can't be read.")
    }
}

extension LibraryStore {
    /// Part of the library is there but couldn't be read: an empty page must not look like an empty library.
    public var isPartlyUnreadable: Bool { libraryProblem != nil || !unreadableIDs.isEmpty }
    /// Changes when a notebook turns out to be damaged or is repaired.
    public var unreadableIDs: Set<UUID> { damagedNotebookIDs.union(unreadableNotebookIDs) }

    /// Names and dates of the notebooks behind `unreadableNotice`, by name. Reads their files: ask when
    /// `unreadableIDs` changes, not on every redraw.
    public func unreadableNotebooks() -> [UnreadableNotebook] {
        unreadableIDs.map { id in
            let file = Layout.notebookFile(Layout.package(rootURL, id)), summary = summaries[id]
            let left = NotebookRebuild.nameAndDate(try? Layout.readIfExists(file))
            let written = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            return UnreadableNotebook(id: id, title: left.title ?? summary?.title, changedAt: left.changedAt ?? summary?.modifiedAt ?? written,
                                      isRepairable: damagedNotebookIDs.contains(id))
        }
        // Those without a name last; the id keeps the order the same every time.
        .sorted { a, b in
            switch (a.title, b.title) {
            case let (x?, y?) where x != y: x.localizedStandardCompare(y) == .orderedAscending
            case (_?, nil): true
            case (nil, _?): false
            default: UUID.precedes(a.id, b.id)
            }
        }
    }

    /// Rebuilds library.json from what can still be read of it, plus a folder or tag named "Recovered …" for each one a
    /// notebook uses that is gone. Throws, changing nothing, when the file isn't damaged but can't be read.
    @discardableResult
    public func repairLibrary() throws -> LibraryRepair {
        do {
            try readLibrary()   // readable after all: nothing to repair
            libraryProblem = nil
            return LibraryRepair()
        } catch StorageError.corruptFile { }

        let left = try Layout.readIfExists(libraryURL).flatMap(JSONSalvage.readable)
        let remains = left.flatMap { try? JSONDecoder().decode(LibraryRemains.self, from: $0.data) }
        var report = LibraryRepair(incomplete: left?.whole != true || remains?.lost != false)
        var folders = remains?.folders ?? [], tags = remains?.tags ?? []

        let read = Set((folders.map(\.id) + tags.map(\.id)).map(\.uuidString) + (remains?.smartFolders ?? []).map(\.id.uuidString))

        var usedFolders = summaries.values.reduce(into: Set<UUID>()) { $0.formUnion($1.folderIDs) }
        var usedTags = summaries.values.reduce(into: Set<UUID>()) { ids, s in
            ids.formUnion(s.tagIDs)
            for p in s.annotatedPages { ids.formUnion(p.tagIDs) }
        }
        // A damaged notebook the index doesn't know: what its repair will bring back.
        for id in damagedNotebookIDs where summaries[id] == nil {
            let package = Layout.package(rootURL, id)
            guard let data = try? Layout.readIfExists(Layout.notebookFile(package)) else { continue }
            let n = NotebookRebuild.rebuild(id, package: package, damaged: data, summary: nil, addPDFPages: false).notebook
            usedFolders.formUnion(n.folderIDs)
            usedTags.formUnion(n.tagIDs)
            for p in n.pages { usedTags.formUnion(p.tagIDs) }
        }
        for id in usedFolders.subtracting(folders.map(\.id)).sorted(by: UUID.precedes) {
            var folder = Folder(id: id, name: freeName("Recovered Folder") { n in folders.contains { $0.name == n } })
            folder.modifiedAt = nil   // merges keep the latest date, and this isn't a change
            folders.append(folder)
            report.renamed += 1
        }
        for id in usedTags.subtracting(tags.map(\.id)).sorted(by: UUID.precedes) {
            tags.append(Tag(id: id, name: freeName("Recovered Tag") { Tag.isNameTaken($0, in: tags) }))
            report.renamed += 1
        }

        // Every field gets a stamp: with none, the next edit would stamp the guessed fields as the user's.
        // A recovered item never takes the stamps of the lost one: its values are not the ones they were given to.
        func stamps<Item: LibraryItem>(_ items: [Item], _ known: [String: [String: Stamp]]?) -> [String: [String: Stamp]] {
            let none = Dictionary(uniqueKeysWithValues: Item.fields.map { ($0.name, Stamp.zero) })
            return Dictionary(uniqueKeysWithValues: items.map(\.id.uuidString).map { id in
                (id, none.merging(read.contains(id) ? known?[id] ?? [:] : [:]) { $1 })
            })
        }
        let old = library, smartFolders = remains?.smartFolders ?? []
        library = LibraryFile(folders: folders, tags: tags, smartFolders: smartFolders, sync: LibrarySyncMeta(
            folders: stamps(folders, remains?.stamps["folders"]), tags: stamps(tags, remains?.stamps["tags"]),
            smartFolders: stamps(smartFolders, remains?.stamps["smartFolders"])))
        libraryLoaded = true
        do {
            try sync.setNeedsRefetch()
            try Layout.setAside(libraryURL)
            #if DEBUG
            try repairFault?()
            #endif
            try saveLibrary()
        } catch {
            libraryLoaded = false
            library = old
            throw error
        }
        libraryProblem = nil
        return report
    }

    /// Notes a notebook that could be repaired, given why it couldn't be read.
    func noteDamage(_ id: UUID, _ error: Error) {
        if isRepairable(id, error) { damagedNotebookIDs.insert(id) }
    }

    /// Damaged, or gone while its pages are still there. (Without pages it is a half-made import: nothing to rebuild.)
    private func isRepairable(_ id: UUID, _ error: Error) -> Bool {
        if case StorageError.corruptFile = error { return true }
        return (error as? CocoaError)?.code == .fileReadNoSuchFile && !NotebookRebuild.pageFiles(Layout.package(rootURL, id)).isEmpty
    }

    /// Rebuilds a damaged notebook.json from what can still be read of it, the library's index and the page files. No
    /// page file, asset or recording is touched. Throws, changing nothing, when the file isn't damaged but can't be read.
    /// ponytail: reads every page on the main actor, like the rest of the store; move it off if a repair takes seconds.
    @discardableResult
    public func repairNotebook(_ id: UUID) throws -> NotebookRepair {
        let package = Layout.package(rootURL, id), file = Layout.notebookFile(package)
        do {
            // Readable after all (an open document, a repair in another window): nothing to repair.
            let notebook = try openDocument(id)?.notebook ?? Layout.readNotebook(package)
            didRepair(notebook)
            return NotebookRepair(title: notebook.title)
        } catch {
            guard isRepairable(id, error) else { throw error }
        }
        // A device that syncs gets lost pages back from the server; PDF pages added here would then be there twice.
        let (notebook, report) = NotebookRebuild.rebuild(id, package: package, damaged: try Layout.readIfExists(file),
                                                         summary: summaries[id], addPDFPages: sync.fetchMark == nil)
        try sync.setNeedsRefetch()
        try Layout.setAside(file)
        #if DEBUG
        try repairFault?()
        #endif
        try Layout.write(notebook, to: file)
        didRepair(notebook)
        return report
    }

    private func didRepair(_ notebook: Notebook) {
        damagedNotebookIDs.remove(notebook.id)
        unreadableNotebookIDs.removeAll { $0 == notebook.id }
        didSave(notebook)
    }
}

extension Layout {
    /// Gives a damaged file a second name, `<name>.corrupt-<ms>.json`, so writing a new one under the first keeps it.
    /// A hard link: it needs no space and is the file itself. A copy with the same bytes from an earlier try is enough.
    static func setAside(_ url: URL) throws {
        let fm = FileManager.default, dir = url.deletingLastPathComponent()
        guard fm.fileExists(atPath: url.path) else { return }
        let prefix = url.deletingPathExtension().lastPathComponent + ".corrupt-"
        for name in try fm.contentsOfDirectory(atPath: dir.path) where name.hasPrefix(prefix) {
            if fm.contentsEqual(atPath: url.path, andPath: dir.appending(path: name).path) { return }
        }
        var ms = millis(Date())
        while fm.fileExists(atPath: dir.appending(path: "\(prefix)\(ms).json").path) { ms += 1 }
        let kept = dir.appending(path: "\(prefix)\(ms).json")
        do { try fm.linkItem(at: url, to: kept) } catch { try fm.copyItem(at: url, to: kept) }   // a disk without links
    }
}

/// What can still be read of library.json.
private struct LibraryRemains: Decodable {
    var folders: [Folder], tags: [Tag], smartFolders: [SmartFolder]
    /// By list ("folders", "tags", "smartFolders"), item and field.
    var stamps: [String: [String: [String: Stamp]]] = [:]
    var lost: Bool

    private enum K: String, CodingKey { case folders, tags, smartFolders, sync }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let f = c.salvage(listOf: Folder.self, .folders), t = c.salvage(listOf: Tag.self, .tags)
        let s = c.salvage(listOf: SmartFolder.self, .smartFolders)
        (folders, tags, smartFolders) = (uniqued(f.items), uniqued(t.items), uniqued(s.items))
        lost = f.lost || t.lost || s.lost
        guard let sync = try? c.nestedContainer(keyedBy: K.self, forKey: .sync) else { return }
        for list in [K.folders, .tags, .smartFolders] {
            stamps[list.rawValue] = sync.salvage(mapOf: [String: Lossy<Stamp>].self, list).mapValues { $0.compactMapValues(\.value) }
        }
    }
}

/// The first item of each id.
private func uniqued<T: Identifiable>(_ items: [T]) -> [T] {
    var seen: Set<T.ID> = []
    return items.filter { seen.insert($0.id).inserted }
}

/// Builds a notebook from what is left of its notebook.json and from its package.
enum NotebookRebuild {
    /// The pages with a file in pages/.
    static func pageFiles(_ package: URL) -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Layout.pagesDir(package).path)) ?? []
        return Set(names.filter { $0.hasSuffix(".json") }.compactMap { UUID(uuidString: String($0.dropLast(5))) })
    }

    /// What a damaged notebook.json still says of its name and last change.
    static func nameAndDate(_ damaged: Data?) -> (title: String?, changedAt: Date?) {
        let left = damaged.flatMap(JSONSalvage.readable).flatMap { try? JSONDecoder().decode(Remains.self, from: $0.data) }
        return (left?.title, left?.modifiedAt)
    }

    static func rebuild(_ id: UUID, package: URL, damaged: Data?, summary: NotebookSummary?, addPDFPages: Bool)
        -> (notebook: Notebook, report: NotebookRepair) {
        let left = damaged.flatMap(JSONSalvage.readable)
        let r = left.flatMap { try? JSONDecoder().decode(Remains.self, from: $0.data) } ?? Remains()
        let whole = left?.whole == true
        var report = NotebookRepair()

        var n = Notebook(id: id, title: r.title ?? summary?.title ?? "Recovered Notebook",
                         defaultPageSize: r.defaultPageSize ?? r.pages.first?.size ?? .a4,
                         defaultPaper: r.defaultPaper ?? summary?.defaultPaper ?? .blank,
                         coverColor: r.coverColor ?? summary?.coverColor ?? .black,
                         createdAt: r.createdAt ?? summary?.createdAt ?? .now)
        report.title = n.title
        n.isFavorite = r.isFavorite ?? summary?.isFavorite ?? false
        n.lastOpenedAt = r.lastOpenedAt ?? summary?.lastOpenedAt
        n.sync = syncMeta(r, whole: whole, summary: summary)
        n.folderIDs = Set(n.sync!.folders.filter(\.value.on).keys)
        n.tagIDs = Set(n.sync!.tags.filter(\.value.on).keys)

        // Every page the file still names, live or trashed, and every page file.
        let live = uniqued(r.pages), infos = Dictionary((live + r.trashedPages).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let liveIDs = Set(live.map(\.id))
        report.guessedPages = r.pagesLost || !whole
        var states: [UUID: PageState] = [:], noOrder: Set<UUID> = [], firstInks: [UUID: Stamp] = [:]
        for page in Set(infos.keys).union(r.pageMetas.keys).union(pageFiles(package)) {
            var content: PageContent?
            // An I/O error counts as unreadable too: the page is listed and its file untouched, so it comes back.
            do { content = try NotebookDocument.readContent(at: Layout.pageFile(package, page), pageID: page) } catch { report.unreadablePages += 1 }
            let known = infos[page]
            if known == nil { report.guessedPages = true }
            let info = known ?? pageInfo(page, content, package: package, notebook: n)
            firstInks[page] = firstInk(content)
            var m: PageMeta
            if let meta = r.pageMetas[page] {
                m = meta
                if known == nil { m.sizeS = .zero; m.paperS = .zero; m.bookmarkS = .zero }   // these values are a guess
            } else {
                noOrder.insert(page)
                m = PageMeta(order: OrderKey("a0"), stamp: .zero)
                m.content = newestInk(content, info)
                for t in info.tagIDs { m.tags[t] = Member(on: true, s: .zero) }
                for l in info.links { m.links[l.id] = Member(on: true, s: .zero) }
                // Known to be trashed, but not since when.
                if known != nil, !liveIDs.contains(page) { m.trashedAt = info.modifiedAt; m.trs = m.content }
            }
            states[page] = PageState(info: info, meta: m)
        }

        // Order: the file's own list, then pages with an order key where it puts them, then the rest by their first ink
        // (the whole stamp: the pages of an import were written in the same millisecond). A list that was cut off has
        // lost its end, so the rest goes there. With no list at all, a page goes before the first one inked later.
        var order = live.map(\.id)
        let extra = states.values.filter { $0.meta.isLive && !liveIDs.contains($0.info.id) }
        for s in extra.filter({ !noOrder.contains($0.info.id) }) {
            let i = order.firstIndex { !noOrder.contains($0) && keyedLess((s.meta.order, s.info.id), (states[$0]!.meta.order, $0)) }
            order.insert(s.info.id, at: i ?? order.count)
        }
        func age(_ page: UUID) -> Stamp { firstInks[page] ?? Stamp(millis: millis(states[page]!.info.createdAt), counter: 0, replica: 0) }
        for page in extra.map(\.info.id).filter(noOrder.contains).sorted(by: { age($0) != age($1) ? age($0) < age($1) : UUID.precedes($0, $1) }) {
            let i = live.isEmpty ? order.firstIndex { firstInks[$0].map { $0 > age(page) } ?? false } : nil
            order.insert(page, at: i ?? order.count)
        }
        if report.guessedPages, addPDFPages {
            for info in missingPDFPages(package, known: states.values.map(\.info)) {
                states[info.id] = PageState(info: info, meta: PageMeta(order: OrderKey("a0"), stamp: .zero))
                noOrder.insert(info.id)
                order.append(info.id)
            }
        }
        if !states.values.contains(where: \.meta.isLive) {   // a notebook keeps at least one page
            let info = PageInfo(size: n.defaultPageSize, paper: n.defaultPaper)
            states[info.id] = PageState(info: info, meta: PageMeta(order: OrderKey("a0"), stamp: .zero))
            noOrder.insert(info.id)
            order.append(info.id)
        }
        var none: SystemRandomNumberGenerator? = nil
        for (page, key) in assignKeys(order.map { (id: $0, key: noOrder.contains($0) ? nil : states[$0]!.meta.order) }, jitter: &none) {
            states[page]!.meta.order = key
            states[page]!.meta.os = .zero
        }

        n.putPages(Array(states.values))
        // putPages dates every page it hasn't seen "now".
        n.setPagesForSync(n.pages.map { var p = $0; p.modifiedAt = states[p.id]?.info.modifiedAt ?? p.modifiedAt; return p })
        n.modifiedAt = r.modifiedAt ?? summary?.modifiedAt ?? n.pages.map(\.modifiedAt).max() ?? .now
        n.deriveDeletedAt()
        return (n, report)
    }

    /// The notebook's own registers. A field keeps its stamp only when its value was read with it.
    private static func syncMeta(_ r: Remains, whole: Bool, summary: NotebookSummary?) -> NotebookSyncMeta {
        var stamps: [String: Stamp] = [:]
        for (field, known) in [("title", r.title != nil), ("cover", r.coverColor != nil), ("pageSize", r.defaultPageSize != nil),
                               ("paper", r.defaultPaper != nil), ("favorite", r.isFavorite != nil)] where known {
            stamps[field] = r.stamps[field]
        }
        var trashedAt = r.trashedAt
        if trashedAt != nil || (whole && r.hasSync) { stamps["trash"] = r.stamps["trash"] }
        else if let date = r.deletedAt ?? summary?.deletedAt {
            trashedAt = date
            stamps["trash"] = Stamp(millis: millis(date), counter: 0, replica: 0)
        }
        func members(_ known: [UUID: Member], _ ids: Set<UUID>?) -> [UUID: Member] {
            known.merging((ids ?? []).map { ($0, Member(on: true, s: .zero)) }) { a, _ in a }
        }
        return NotebookSyncMeta(stamps: stamps, trashedAt: trashedAt, folders: members(r.folders, r.folderIDs ?? summary?.folderIDs),
                                tags: members(r.tags, r.tagIDs ?? summary?.tagIDs), pages: [:], trashedPages: [])
    }

    /// A page only its files still know. Its newest version has its size, paper and links.
    private static func pageInfo(_ id: UUID, _ content: PageContent?, package: URL, notebook: Notebook) -> PageInfo {
        struct Versions: Decodable { var versions: [Lossy<VersionRecord>] }
        let versions = package.appending(path: "history/\(id.uuidString)/versions.json")
        let last = (try? Data(contentsOf: versions)).flatMap { try? JSONDecoder().decode(Versions.self, from: $0) }?
            .versions.compactMap(\.value).last
        let written = (try? FileManager.default.attributesOfItem(atPath: Layout.pageFile(package, id).path))?[.modificationDate] as? Date
        var info = PageInfo(id: id, size: last?.shape?.size ?? notebook.defaultPageSize, paper: last?.paper ?? notebook.defaultPaper,
                            createdAt: firstInk(content).map { Date(timeIntervalSince1970: Double($0.millis) / 1000) } ?? written ?? .now,
                            links: last?.links ?? [])
        info.modifiedAt = written ?? info.createdAt
        return info
    }

    private static func firstInk(_ content: PageContent?) -> Stamp? {
        content?.sync?.meta.values.map { min($0.zs, $0.gs, $0.ss, $0.ts, $0.rs) }.filter { $0 > .zero }.min()
    }

    /// The page's `content` register: the newest add or edit of an element still on it.
    private static func newestInk(_ content: PageContent?, _ info: PageInfo) -> Stamp {
        guard let content, !content.elements.isEmpty else { return .zero }
        guard let sync = content.sync else { return Stamp(millis: millis(info.modifiedAt), counter: 0, replica: 0) }
        return content.elements.compactMap { sync.meta[$0.id] }.map { max($0.gs, $0.ss, $0.ts, $0.removed ? .zero : $0.rs) }.max() ?? .zero
    }

    /// The pages of the notebook's PDFs that no known page shows. A PDF page without ink has no file of its own.
    private static func missingPDFPages(_ package: URL, known: [PageInfo]) -> [PageInfo] {
        let shown = Set(known.compactMap { p in p.pdfBacking.map { "\($0.assetID)/\($0.pageIndex)" } })
        let dir = Layout.assetsDir(package)
        var out: [PageInfo] = []
        for asset in ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where !asset.hasPrefix(".") {
            guard let data = try? Data(contentsOf: dir.appending(path: asset), options: .mappedIfSafe),
                  data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil, let sizes = try? PDFSupport.pageSizes(data) else { continue }
            for (i, size) in sizes.enumerated() where !shown.contains("\(asset)/\(i)") {
                out.append(PageInfo(size: size, pdfBacking: PDFPageRef(assetID: asset, pageIndex: i)))
            }
        }
        return out
    }

    /// What can still be read of notebook.json.
    private struct Remains: Decodable {
        var title: String?, defaultPageSize: PageSize?, defaultPaper: PaperStyle?, coverColor: ColorRGBA?, isFavorite: Bool?
        var folderIDs: Set<UUID>?, tagIDs: Set<UUID>?
        var createdAt: Date?, modifiedAt: Date?, lastOpenedAt: Date?, deletedAt: Date?
        var pages: [PageInfo] = [], pagesLost = true
        var hasSync = false
        var stamps: [String: Stamp] = [:], trashedAt: Date?
        var folders: [UUID: Member] = [:], tags: [UUID: Member] = [:]
        var pageMetas: [UUID: PageMeta] = [:], trashedPages: [PageInfo] = []

        private enum K: String, CodingKey {
            case title, defaultPageSize, defaultPaper, coverColor, isFavorite, folderIDs, tagIDs
            case createdAt, modifiedAt, lastOpenedAt, deletedAt, pages, sync
        }
        private enum S: String, CodingKey { case stamps, trashedAt, folders, tags, pages, trashedPages }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            title = c.salvage(String.self, .title)
            defaultPageSize = c.salvage(PageSize.self, .defaultPageSize)
            defaultPaper = c.salvage(PaperStyle.self, .defaultPaper)
            coverColor = c.salvage(ColorRGBA.self, .coverColor)
            isFavorite = c.salvage(Bool.self, .isFavorite)
            if c.contains(.folderIDs) { folderIDs = Set(c.salvage(listOf: UUID.self, .folderIDs).items) }
            if c.contains(.tagIDs) { tagIDs = Set(c.salvage(listOf: UUID.self, .tagIDs).items) }
            createdAt = c.salvage(Date.self, .createdAt)
            modifiedAt = c.salvage(Date.self, .modifiedAt)
            lastOpenedAt = c.salvage(Date.self, .lastOpenedAt)
            deletedAt = c.salvage(Date.self, .deletedAt)
            (pages, pagesLost) = c.salvage(listOf: PageInfo.self, .pages)
            guard let s = try? c.nestedContainer(keyedBy: S.self, forKey: .sync) else { return }
            hasSync = true
            func byID<V>(_ map: [String: V]) -> [UUID: V] {
                Dictionary(map.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
            }
            stamps = s.salvage(mapOf: Stamp.self, .stamps)
            trashedAt = s.salvage(Date.self, .trashedAt)
            folders = byID(s.salvage(mapOf: Member.self, .folders))
            tags = byID(s.salvage(mapOf: Member.self, .tags))
            pageMetas = byID(s.salvage(mapOf: PageMeta.self, .pages))
            trashedPages = s.salvage(listOf: PageInfo.self, .trashedPages).items
        }
    }
}
