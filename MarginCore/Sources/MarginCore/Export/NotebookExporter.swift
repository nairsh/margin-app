import CoreGraphics
import Foundation
import ImageIO

/// Everything an export needs, taken on the main actor so the export itself can run anywhere.
/// Get one from `LibraryStore.exportSource(_:)`. Page content is read from the package file by file.
public struct ExportSource: Sendable {
    public private(set) var notebook: Notebook
    let packageURL: URL
    /// Live tags and folders only (ADR-010: dead ids are ignored).
    var tagNames: [UUID: String]
    var folderNames: [UUID: String]
    /// Titles of every notebook in the library, for link targets.
    var notebookTitles: [UUID: String]
    /// Page numbers (from 1) in the whole notebook, kept by `restricted(to:)` so warnings name the pages people know.
    /// nil = this is the whole notebook.
    var originalPageNumbers: [UUID: Int]? = nil

    /// Pages were left out (`restricted(to:)`). A Margin bundle refuses such a source: its recordings, flashcards and
    /// original PDFs belong to the whole notebook and would expose the pages left out.
    var isRestricted: Bool { originalPageNumbers != nil }

    /// The same notebook with only `pageIDs`, in page order (T5 "Export" of selected pages). Links to pages left
    /// out are dropped by `PDFNavigation` like links outside a page range. Unknown ids are ignored.
    public func restricted(to pageIDs: Set<UUID>) -> ExportSource {
        guard notebook.pages.contains(where: { !pageIDs.contains($0.id) }) else { return self }
        let numbers = originalPageNumbers
            ?? Dictionary(notebook.pages.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a })
        var notebook = notebook
        let modified = notebook.modifiedAt
        for page in notebook.pages where !pageIDs.contains(page.id) { notebook.removePage(id: page.id) }
        notebook.modifiedAt = modified
        var source = self
        source.notebook = notebook
        source.originalPageNumbers = numbers.filter { pageIDs.contains($0.key) }
        return source
    }
}

/// Flattened PDF and open-data bundle export (ADR-011, docs/format.md). Both run off the main actor, read and
/// write one page at a time, stop at the next page on Task cancellation, and write through a hidden temp sibling
/// that is moved into place only when complete, so a cancel or failure leaves nothing at the destination.
public enum NotebookExporter {
    public static var defaultAppVersion: String {
        let info = Bundle.main.infoDictionary
        return "Margin \(info?["CFBundleShortVersionString"] as? String ?? "dev") (\(info?["CFBundleVersion"] as? String ?? "0"))"
    }

    /// Called with the page number (1-based, in the whole notebook) of a page whose file can't be decoded.
    public typealias UnreadablePageHandler = @Sendable (_ pageNumber: Int) -> Void

    /// `pages`: zero-based indices into `notebook.pages`; nil = all. `progress(done, total)` is called after each page.
    /// PDF backgrounds stay vector (the original page is drawn as a form), paper, ink, text and images are drawn on
    /// top as vectors by `PageRenderer`, and every page keeps its size.
    /// `onUnreadablePage` nil: a page that can't be decoded fails the export. Set: the page is reported and written
    /// with only its paper and PDF background (ADR-023). Disk, permission and cancellation errors always fail.
    /// (`onUnreadablePage` comes last so a trailing closure still means `progress`.)
    /// It carries links between exported pages and an outline of bookmarks and imported PDF outlines
    /// (ADR-025, `PDFNavigation`).
    public static func exportPDF(_ source: ExportSource, pages: Range<Int>? = nil, to destination: URL,
                                 progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in },
                                 onUnreadablePage: UnreadablePageHandler? = nil) async throws {
        let all = source.notebook.pages
        let range = pages ?? all.indices
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= all.count else { throw ExportError.invalidPageRange }
        let pdfs = PDFPageRenderer(capacity: 2)
        let navigation = PDFNavigation(notebook: source.notebook, range: range)
        try writeAtomically(to: destination) { tmp in
            let info = [kCGPDFContextTitle: source.notebook.title, kCGPDFContextCreator: "Margin"] as CFDictionary
            guard let ctx = CGContext(tmp as CFURL, mediaBox: nil, info) else { throw CocoaError(.fileWriteUnknown) }
            var closed = false
            defer { if !closed { ctx.closePDF() } }
            for (done, i) in range.enumerated() {
                try Task.checkCancellation()
                let page = all[i]
                let content = try readPage(source, page, number: i + 1, onUnreadablePage) ?? PageContent(pageID: page.id)
                autoreleasepool {
                    var box = mediaBox(page)
                    ctx.beginPage(mediaBox: &box)
                    ctx.saveGState()
                    // PDF space is y up: flip to PageRenderer's top-left, y-down page points.
                    ctx.translateBy(x: 0, y: box.height)
                    ctx.scaleBy(x: 1, y: -1)
                    var images: [AssetRef.ID: CGImage?] = [:]   // per page: bounded memory
                    PageRenderer.draw(page: page, content: content, in: ctx, rect: box,
                                      image: { id in
                                          if let hit = images[id] { return hit }
                                          let img = loadImage(source.assetURL(id))
                                          images[id] = img
                                          return img
                                      },
                                      pdf: { try? pdfs.document($0, at: source.assetURL($0)) })
                    ctx.restoreGState()
                    navigation.add(toPage: done, in: ctx)
                    ctx.endPage()
                }
                progress(done + 1, range.count)
            }
            try Task.checkCancellation()
            let outline = PDFNavigation.outline(notebook: source.notebook, range: range) { asset in
                (try? PDFOutline.items(at: source.assetURL(asset))) ?? []
            }
            if !outline.isEmpty { CGPDFContextSetOutline(ctx, PDFNavigation.dictionary(outline)) }
            ctx.closePDF()
            closed = true
        }
    }

    /// The page's box, or US Letter when its size is unusable.
    static func mediaBox(_ page: PageInfo) -> CGRect {
        let w = page.size.width, h = page.size.height
        return w.isFinite && h.isFinite && w > 0 && h > 0 ? CGRect(x: 0, y: 0, width: w, height: h)
            : CGRect(x: 0, y: 0, width: PageSize.letter.width, height: PageSize.letter.height)
    }

    /// nil = the page file can't be decoded and the caller accepts that (`onUnreadable` set).
    static func readPage(_ source: ExportSource, _ page: PageInfo, number: Int, _ onUnreadable: UnreadablePageHandler?) throws -> PageContent? {
        do { return try NotebookDocument.readContent(at: Layout.pageFile(source.packageURL, page.id), pageID: page.id) }
        catch StorageError.corruptPage(_) where onUnreadable != nil {
            onUnreadable?(source.originalPageNumbers?[page.id] ?? number)
            return nil
        }
    }

    /// Writes `<title>.marginexport/` into `directory` (a free name: "Title 2.marginexport" if taken) and returns it.
    /// Images are always copied; the original PDFs only when `includePDFs`. `progress(done, total)` counts pages.
    /// `onUnreadablePage` set: a page that can't be decoded is reported and exported blank with `"unreadable": true`,
    /// and listed in the manifest's `unreadablePages` (ADR-023). nil: it fails the export.
    /// Throws `ExportError.restrictedBundle` for a source with pages left out: recordings, flashcards and original
    /// PDFs span the whole notebook, so a partial bundle would leak the pages left out.
    @discardableResult
    public static func exportBundle(_ source: ExportSource, into directory: URL, includePDFs: Bool = true,
                                    appVersion: String = defaultAppVersion, exportedAt: Date = .now,
                                    progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in },
                                    onUnreadablePage: UnreadablePageHandler? = nil) async throws -> URL {
        guard !source.isRestricted else { throw ExportError.restrictedBundle }
        let n = source.notebook
        let destination = freeName(for: n.title, in: directory)
        try writeAtomically(to: destination) { tmp in
            let fm = FileManager.default
            try fm.createDirectory(at: tmp.appending(path: "pages"), withIntermediateDirectories: true)
            try fm.createDirectory(at: tmp.appending(path: "assets"), withIntermediateDirectories: false)
            let enc = ExportFormat.encoder(pretty: false)
            var kinds: [AssetRef.ID: AssetRef.Kind] = [:]
            let recordings = try source.recordings()
            for r in recordings { kinds[r.assetID] = .audio }
            var timeline: [UUID: [ExportFormat.TimedStrokeDTO]] = [:]
            let pageNumbers = Dictionary(n.pages.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a })
            var unreadable: [Int] = []
            for (i, page) in n.pages.enumerated() {
                try Task.checkCancellation()
                let read = try readPage(source, page, number: i + 1, onUnreadablePage)
                if read == nil { unreadable.append(i + 1) }
                let content = read ?? PageContent(pageID: page.id)
                if let pdf = page.pdfBacking { kinds[pdf.assetID] = .pdf }
                for case .image(let img) in content.elements { kinds[img.assetID] = .image }
                if !recordings.isEmpty {
                    for case .stroke(let s) in content.elements {
                        guard let p = AudioSync.position(of: s, in: recordings) else { continue }
                        timeline[p.recordingID, default: []].append(.init(page: i + 1, id: s.id, at: p.time))
                    }
                }
                let pdfDTO: ExportFormat.PDFDTO? = page.pdfBacking.map { (ref: PDFPageRef) -> ExportFormat.PDFDTO in
                    ExportFormat.PDFDTO(asset: ref.assetID, pageIndex: ref.pageIndex, rotation: ref.rotation != 0 ? ref.rotation : nil)
                }
                let dto = ExportFormat.PageDTO(
                    formatVersion: ExportFormat.formatVersion, number: i + 1, id: page.id,
                    size: .init(width: page.size.width, height: page.size.height), paper: ExportFormat.paper(page.paper),
                    pdf: pdfDTO,
                    tags: source.names(page.tagIDs),
                    links: page.links.map { l in
                        .init(id: l.id, rect: ExportFormat.rect(l.rect), target: .init(
                            notebookID: l.target.notebookID, notebookTitle: source.notebookTitles[l.target.notebookID],
                            pageID: l.target.pageID,
                            pageNumber: l.target.notebookID == n.id ? l.target.pageID.flatMap { pageNumbers[$0] } : nil,
                            rect: l.target.rect.map(ExportFormat.rect)))
                    },
                    elements: content.elements.map(ExportFormat.element),
                    bookmark: page.bookmark, unreadable: read == nil ? true : nil)
                try enc.encode(dto).write(to: tmp.appending(path: "pages/\(i + 1).json"))
                progress(i + 1, n.pages.count)
            }
            var assets: [ExportFormat.AssetDTO] = []
            for (id, kind) in kinds.sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                let src = source.assetURL(id)
                let size = (try? fm.attributesOfItem(atPath: src.path))?[.size] as? Int
                let include = size != nil && (kind != .pdf || includePDFs) && ExportFormat.isAssetID(id)
                // A clone on APFS: no extra disk space, and a 200 MB PDF is never loaded.
                if include { try fm.copyItem(at: src, to: tmp.appending(path: "assets/\(id)")) }
                assets.append(.init(id: id, kind: kind.rawValue, byteCount: size, included: include))
            }
            let manifest = ExportFormat.Manifest(
                format: ExportFormat.formatName, formatVersion: ExportFormat.formatVersion, app: appVersion,
                exportedAt: ExportFormat.date(exportedAt),
                notebook: .init(id: n.id, title: n.title, createdAt: ExportFormat.date(n.createdAt), modifiedAt: ExportFormat.date(n.modifiedAt),
                                coverColor: ExportFormat.hex(n.coverColor), favorite: n.isFavorite, tags: source.names(n.tagIDs),
                                folders: n.folderIDs.compactMap { source.folderNames[$0] }.sorted(),
                                defaultPageSize: .init(width: n.defaultPageSize.width, height: n.defaultPageSize.height),
                                defaultPaper: ExportFormat.paper(n.defaultPaper)),
                pageCount: n.pages.count, assets: assets, unreadablePages: unreadable.isEmpty ? nil : unreadable)
            try ExportFormat.encoder(pretty: true).encode(manifest).write(to: tmp.appending(path: "manifest.json"))
            if !recordings.isEmpty {
                let dto = ExportFormat.TimelineDTO(formatVersion: ExportFormat.formatVersion, recordings: recordings.map { r in
                    ExportFormat.RecordingDTO(id: r.id, asset: r.assetID, startedAt: ExportFormat.date(r.startedAt), duration: r.duration, title: r.title, pauses: r.pauses,
                          strokes: (timeline[r.id] ?? []).sorted { ($0.at, $0.page, $0.id.uuidString) < ($1.at, $1.page, $1.id.uuidString) })
                })
                try enc.encode(dto).write(to: tmp.appending(path: "audio.json"))
            }
            let cards = try source.cards()
            if !cards.isEmpty {
                let dto = ExportFormat.DeckDTO(formatVersion: ExportFormat.formatVersion, cards: cards.map { s in
                    let r = s.review
                    let src = s.card.source.flatMap { c in
                        pageNumbers[c.pageID].map { ExportFormat.CardSourceDTO(page: $0, rect: c.rect.map { ExportFormat.rect($0) }) }
                    }
                    return ExportFormat.CardDTO(
                        id: s.card.id, front: s.card.front, back: s.card.back, createdAt: ExportFormat.date(s.card.createdAt), source: src,
                        review: ExportFormat.ReviewDTO(due: ExportFormat.date(r.due), interval: r.interval, ease: r.ease, repetitions: r.repetitions,
                                                       lapses: r.lapses, lastReviewedAt: r.lastReviewedAt.map { ExportFormat.date($0) }))
                })
                try enc.encode(dto).write(to: tmp.appending(path: "cards.json"))
            }
        }
        return destination
    }

    // MARK: Helpers

    /// Runs `body` against a hidden temp sibling of `destination`, then moves it into place (replacing an existing
    /// item). Any error, cancellation included, removes the temp item and leaves `destination` untouched.
    static func writeAtomically(to destination: URL, _ body: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let tmp = destination.deletingLastPathComponent().appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try body(tmp)
            try Task.checkCancellation()
            if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: tmp) }
            else { try fm.moveItem(at: tmp, to: destination) }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// "<title>.marginexport", or "<title> 2.marginexport", … when taken. Slashes, colons and a leading dot are replaced.
    static func freeName(for title: String, in directory: URL) -> URL {
        var base = ExportFileName.fitting(title.map { $0 == "/" || $0 == ":" ? "-" : $0 }.prefix(100)).trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasPrefix(".") { base = "-" + base.dropFirst() }
        if base.isEmpty { base = "Notebook" }
        func url(_ name: String) -> URL {
            directory.appending(path: "\(name).\(ExportFormat.bundleExtension)", directoryHint: .isDirectory)
        }
        return url(MarginCore.freeName(base) { FileManager.default.fileExists(atPath: url($0).path) })
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

extension ExportSource {
    func assetURL(_ id: AssetRef.ID) -> URL { Layout.assetsDir(packageURL).appending(path: id) }
    func names(_ ids: Set<UUID>) -> [String] { ids.compactMap { tagNames[$0] }.sorted() }
    /// Live recordings, oldest first. An unreadable `audio.json` fails the export rather than dropping audio.
    func recordings() throws -> [AudioRecording] {
        RecordingState.live(try Sidecar.read(packageURL))
    }
    /// Live flashcards, oldest first.
    func cards() throws -> [CardState] { CardState.live(try Sidecar.read(packageURL)) }
}

// MARK: Library side

extension LibraryStore {
    /// The notebook as it is now, with unsaved changes when it is open. Saves nothing.
    public func currentNotebook(_ id: UUID) throws -> Notebook {
        guard summaries[id] != nil else { throw StorageError.notebookNotFound(id) }
        return try openDocument(id)?.notebook ?? Layout.readNotebook(Layout.package(rootURL, id))
    }

    /// `exportSource`, but the open document is saved off the main actor (THE-39). What is drawn during that save is in
    /// the export too.
    public func savedExportSource(_ id: UUID) async throws -> ExportSource {
        // Asked for again each time: it can be deleted or closed meanwhile.
        while true {
            if let doc = openDocument(id) {
                guard doc.hasUnsavedChanges || doc.isSaving else { return try makeExportSource(id) }
                try await doc.saveInBackground()
            } else {
                guard summaries[id] != nil else { throw StorageError.notebookNotFound(id) }
                // Closed: its file is read off the main actor. Opened meanwhile, the document counts.
                let saved = try await Self.readSaved(Layout.package(rootURL, id))
                if openDocument(id) == nil { return try makeExportSource(id, saved: saved) }
            }
        }
    }

    /// Saves the notebook's open document first (if any), so the export sees every edit. On the main actor: the app
    /// uses `savedExportSource`.
    public func exportSource(_ id: UUID) throws -> ExportSource {
        try openDocument(id)?.save()
        return try makeExportSource(id)
    }

    /// `async` and not main-actor isolated, so it runs on a worker thread.
    private nonisolated static func readSaved(_ package: URL) async throws -> Notebook { try Layout.readNotebook(package) }

    /// The document, if open, has just been saved. `saved`: the file, already read.
    private func makeExportSource(_ id: UUID, saved: Notebook? = nil) throws -> ExportSource {
        guard summaries[id] != nil else { throw StorageError.notebookNotFound(id) }
        return ExportSource(notebook: try openDocument(id)?.notebook ?? saved ?? currentNotebook(id), packageURL: Layout.package(rootURL, id),
                            tagNames: Dictionary(tags.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
                            folderNames: Dictionary(folders.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
                            notebookTitles: summaries.mapValues(\.title))
    }

    /// Imports a `.marginexport` bundle as a new notebook: new notebook, page, element and link ids; the same
    /// strokes (geometry, colours, draw order), text, images, papers, sizes and PDF backgrounds. Tags are matched
    /// to live tags by name and created when missing. Links to pages of the same notebook follow the new ids; links
    /// to other notebooks keep their target ids. A PDF background whose file wasn't exported is dropped (the page
    /// keeps its size). Asset bytes are re-hashed, never trusted by name. Everything is stamped and pending for sync.
    ///
    /// ADR-023: the bundle is read and checked off the main actor, one page at a time, with `progress(done, total)`
    /// after each page; Task cancellation stops it there. The notebook is built in `Notebooks/.import-<id>` and
    /// moved into place with one rename, so a failure or cancel leaves no notebook, no pending records and no purge
    /// record (no other device ever saw it). Pages marked unreadable in the bundle import blank and are listed in
    /// the result.
    @discardableResult
    public func importBundle(at url: URL, folderID: Folder.ID? = nil,
                             progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> ImportResult {
        try await importBundle(at: url, folderID: folderID, salvage: false, progress: progress)
    }

    /// `salvage` (a backup: perhaps the only copy): a damaged or missing page comes in blank and is listed in
    /// `unreadablePages`, or in `partialPages` without its damaged parts. A damaged `cards.json` or `audio.json` is left
    /// out, and named in `unreadableFiles`; so is one with single damaged values. Without it they refuse the bundle, which may just not have finished downloading.
    func importBundle(at url: URL, folderID: Folder.ID?, salvage: Bool,
                      progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> ImportResult {
        let id = UUID()
        let staging = Layout.staging(rootURL, ".import-", id)
        importing.insert(id)
        defer { importing.remove(id) }
        var createdTags: [Tag.ID] = []
        do {
            let prepared = try await ExportFormat.prepareImport(bundle: url, notebookID: id, staging: staging, salvage: salvage, progress: progress)
            try Task.checkCancellation()
            // Main actor from here: tags, stamps and pending keys. Tags only now, so a bundle that fails above creates none.
            var tagIDs: [String: Tag.ID] = [:]
            for name in Set(prepared.notebookTags + prepared.pageTags.joined()) {
                if let t = tags.first(where: { Tag.normalized($0.name) == Tag.normalized(name) }) { tagIDs[name] = t.id }
                else if let t = try? createTag(name: name) { tagIDs[name] = t.id; createdTags.append(t.id) }   // best effort: no library, no tags
            }
            var notebook = prepared.notebook
            if let folderID, folder(for: folderID) != nil { notebook.folderIDs = [folderID] }   // it may be gone by now
            notebook.tagIDs = Set(prepared.notebookTags.compactMap { tagIDs[$0] })
            var pages = prepared.pages
            for i in pages.indices { pages[i].0.tagIDs = Set(prepared.pageTags[i].compactMap { tagIDs[$0] }) }
            // Before the document exists: its edits are stamped only when the notebook has a sync block.
            sync.didCreate(&notebook)
            let h = sync.tick()
            try sync.persist()
            let doc = try stagedDocument(notebook, in: staging)
            // Stamping runs on the main actor: in batches, yielding between them, so a big bundle doesn't freeze the UI.
            for start in stride(from: 0, to: pages.count, by: Self.importBatch) {
                try Task.checkCancellation()
                try doc.appendImportedPages(Array(pages[start..<min(start + Self.importBatch, pages.count)]))
                await Task.yield()
            }
            pages = []
            try await doc.saveInBackground()
            try writeNewSidecar(prepared.recordings.map { RecordingState(recording: $0) }, stamp: h, of: id, in: staging)
            try writeNewSidecar(prepared.cards, stamp: h, of: id, in: staging)
            #if DEBUG
            try importFault?("beforeMove")
            #endif
            // No suspension between the cancellation check and the rename.
            try Task.checkCancellation()
            try place(doc)
            return ImportResult(notebook: summaries[id]!, unreadablePages: prepared.unreadablePages, missingFiles: prepared.missingFiles,
                                unreadableFiles: prepared.unreadableFiles, partialPages: prepared.partialPages)
        } catch {
            // Tags this import made would outlive it. Tombstoned, not dropped: sync may already have sent them.
            for tag in createdTags { try? deleteTag(tag) }
            discardStaged(id, in: staging)
            throw error
        }
    }

    /// Pages stamped per main-actor step in `importBundle`. Measured in ADR-023.
    static let importBatch = 50
}

/// What `LibraryStore.importBundle` made.
public struct ImportResult: Sendable {
    public let notebook: NotebookSummary
    /// Page numbers (1-based) that were unreadable when the bundle was exported. They are blank.
    public let unreadablePages: [Int]
    /// PDFs, images and recordings the bundle says it holds but doesn't.
    public let missingFiles: Int
    /// "cards.json", "audio.json": damaged, so left out; with " (part)", only some values in it. "assets/<id>": imported, but changed since the export, so perhaps
    /// damaged. Only when restoring a backup.
    let unreadableFiles: [String]
    /// 1-based positions of pages that came in without a damaged element or link. Only when restoring a backup.
    let partialPages: [Int]
}
