import CoreGraphics
import Foundation

/// The open-data export bundle (docs/format.md, ADR-011). These DTOs are the stable schema: internal model types
/// can change freely; a change here is a format change. Readers ignore keys they don't know.
enum ExportFormat {
    /// The version every bundle, page and side file is written as, and the highest this build reads. Bump only for a
    /// change an old reader would misread. Adding a key or an element type is not one. 2 = a page's `pdf.rotation`
    /// (ADR-028).
    static let formatVersion = 2
    static let bundleExtension = "marginexport"
    static let formatName = "margin-export"

    struct Manifest: Codable {
        var format: String
        var formatVersion: Int
        var app: String
        var exportedAt: String
        var notebook: NotebookDTO
        /// Pages are `pages/1.json` … `pages/<pageCount>.json`, in order.
        var pageCount: Int
        /// Every asset a page references, sorted by id. `included` = the file is in `assets/`.
        var assets: [AssetDTO]
        /// Page numbers whose page file couldn't be read when exporting; they are blank in the bundle. Missing = none.
        /// Added without a version bump (a new key, ADR-023).
        var unreadablePages: [Int]? = nil
    }

    struct NotebookDTO: Codable {
        var id: UUID
        var title: String
        var createdAt: String
        var modifiedAt: String
        var coverColor: String
        var favorite: Bool
        /// Names, sorted. Live tags and folders only.
        var tags: [String]
        var folders: [String]
        var defaultPageSize: SizeDTO
        var defaultPaper: PaperDTO
    }

    struct AssetDTO: Codable {
        var id: String
        var kind: String
        /// nil when the file isn't on this device (not downloaded yet).
        var byteCount: Int?
        var included: Bool
    }

    struct PageDTO: Codable {
        var formatVersion: Int
        var number: Int
        var id: UUID
        var size: SizeDTO
        var paper: PaperDTO
        var pdf: PDFDTO?
        var tags: [String]
        var links: [LinkDTO]
        var elements: [ElementDTO]
        /// Missing = not bookmarked; "" = bookmarked without a title. Added without a version bump (a new key).
        var bookmark: String? = nil
        /// true = the page's ink couldn't be read when exporting, so `elements` is empty. Missing = readable (ADR-023).
        var unreadable: Bool? = nil
    }

    struct SizeDTO: Codable { var width: Double; var height: Double }
    struct PaperDTO: Codable { var pattern: String; var spacing: Double; var lineColor: String; var backgroundColor: String }
    /// `rotation`: clockwise quarter turns (1...3) on top of the PDF page's own `/Rotate`; missing = 0. Written only
    /// when set.
    struct PDFDTO: Codable { var asset: String; var pageIndex: Int; var rotation: Int? = nil }
    struct LinkDTO: Codable { var id: UUID; var rect: [Double]; var target: TargetDTO }
    struct TargetDTO: Codable {
        var notebookID: UUID
        var notebookTitle: String?
        var pageID: UUID?
        /// Set when the target page is in this notebook.
        var pageNumber: Int?
        var rect: [Double]?
    }

    /// `audio.json`, written only when the notebook has recordings: each recording (its file is `assets/<asset>`)
    /// and the strokes written during it, with their time in the audio.
    struct TimelineDTO: Codable { var formatVersion: Int; var recordings: [RecordingDTO] }
    struct RecordingDTO: Codable {
        var id: UUID
        var asset: String
        var startedAt: String
        /// Seconds.
        var duration: Double
        /// The person's name for it.
        var title: String? = nil
        /// Where recording was paused: `at` seconds into the audio, for `length` seconds.
        var pauses: [RecordingPause]? = nil
        /// Sorted by `at`.
        var strokes: [TimedStrokeDTO]
    }
    /// `page` is the page number, `id` the stroke's element id, `at` seconds into the recording.
    struct TimedStrokeDTO: Codable { var page: Int; var id: UUID; var at: Double }

    /// `cards.json`, written only when the notebook has flashcards: each live card with its SM-2 schedule.
    struct DeckDTO: Codable { var formatVersion: Int; var cards: [CardDTO] }
    struct CardDTO: Codable {
        var id: UUID
        var front: String
        var back: String
        var createdAt: String
        /// nil when the card has no source, or its page is no longer in the notebook.
        var source: CardSourceDTO?
        var review: ReviewDTO
    }
    /// `page` is the page number.
    struct CardSourceDTO: Codable { var page: Int; var rect: [Double]? }
    struct ReviewDTO: Codable {
        var due: String
        /// Days.
        var interval: Double
        var ease: Double
        var repetitions: Int
        var lapses: Int
        var lastReviewedAt: String?
    }

    /// One flat shape for every element kind; fields that don't apply are omitted.
    struct ElementDTO: Codable {
        var type: String
        var id: UUID
        var tool: String?
        var penStyle: String?
        /// Stroke only, when not solid: "dashed" or "dotted".
        var lineStyle: String?
        var color: String?
        var width: Float?
        /// [x, y, pressure, altitude, azimuth, t] per sample.
        var points: [[Float]]?
        var frame: [Double]?
        var text: String?
        var fontSize: Double?
        var fillColor: String?
        /// Text only, when styled (ADR-030): offsets in UTF-16 code units.
        var runs: [RunDTO]?
        var asset: String?
        /// Stroke only, when known: ISO 8601 time of the first sample (audio sync, docs/study-ai.md).
        var startedAt: String?
    }

    struct RunDTO: Codable {
        var start: Int
        var length: Int
        var bold, italic, underline, strikethrough: Bool?
        var font: String?
        var fontSize: Double?
        var color, highlight: String?
        var align: String?
    }

    static func run(_ r: TextRun) -> RunDTO {
        RunDTO(start: r.start, length: r.length, bold: r.bold ? true : nil, italic: r.italic ? true : nil, underline: r.underline ? true : nil,
               strikethrough: r.strikethrough ? true : nil, font: r.font, fontSize: r.fontSize, color: r.color.map(hex),
               highlight: r.highlight.map(hex), align: r.align?.rawValue)
    }

    /// Unknown alignments read as left; bad ranges are dropped by `TextElement`.
    static func run(_ d: RunDTO) throws -> TextRun {
        TextRun(start: d.start, length: d.length, bold: d.bold ?? false, italic: d.italic ?? false, underline: d.underline ?? false,
                strikethrough: d.strikethrough ?? false, font: d.font, fontSize: d.fontSize, color: try d.color.map(color),
                highlight: try d.highlight.map(color), align: d.align.flatMap(TextAlign.init(rawValue:)))
    }

    // MARK: Encoding

    /// Non-finite numbers (never drawn, but kept so a round trip is exact) are written as these strings.
    static func encoder(pretty: Bool) -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return d
    }

    static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    /// To the nearest millisecond: the style alone cuts the rest off, and most dates are stored just under theirs, so every
    /// round trip lost a millisecond.
    static func date(_ d: Date) -> String {
        // A quarter over the whole millisecond: right whether the style cuts or rounds.
        Date(timeIntervalSinceReferenceDate: ((d.timeIntervalSinceReferenceDate * 1000).rounded() + 0.25) / 1000).formatted(dateStyle)
    }
    static func date(_ s: String) -> Date? { try? Date(s, strategy: dateStyle) }

    static func hex(_ c: ColorRGBA) -> String { String(format: "#%02X%02X%02X%02X", c.r, c.g, c.b, c.a) }
    static func color(_ s: String) throws -> ColorRGBA {
        guard s.utf8.count == 9, s.hasPrefix("#"), s.dropFirst().allSatisfy(\.isHexDigit), let v = UInt32(s.dropFirst(), radix: 16)
        else { throw ExportError.invalidBundle("bad colour \(s)") }
        return ColorRGBA(r: UInt8(v >> 24), g: UInt8(v >> 16 & 0xFF), b: UInt8(v >> 8 & 0xFF), a: UInt8(v & 0xFF))
    }

    static func rect(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map(Double.init) }
    static func rect(_ a: [Double]) throws -> CGRect {
        guard a.count == 4 else { throw ExportError.invalidBundle("rect needs 4 numbers") }
        return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
    }

    /// Page sizes from a bundle are untrusted: 1...200,000 pt per side, finite. PDF's own limit is 14,400, but larger pages
    /// exist (plans, posters) and Margin opens them, so a backup must bring them back.
    /// A huge size would make drawing the paper pattern allocate without bound.
    static func size(_ s: SizeDTO) throws -> PageSize {
        let ok = (1...200_000).contains(s.width) && (1...200_000).contains(s.height)
        guard ok else { throw ExportError.invalidBundle("page size \(s.width) x \(s.height) is out of range") }
        return PageSize(width: s.width, height: s.height)
    }

    /// Asset ids become file names: only a lowercase hex SHA-256 is accepted, so no id can reach outside `assets/`.
    static func isAssetID(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func paper(_ p: PaperStyle) -> PaperDTO {
        PaperDTO(pattern: p.pattern.rawValue, spacing: p.spacing, lineColor: hex(p.lineColor), backgroundColor: hex(p.backgroundColor))
    }

    /// Unknown patterns read as blank.
    static func paper(_ p: PaperDTO) throws -> PaperStyle {
        PaperStyle(pattern: .init(rawValue: p.pattern) ?? .blank, spacing: p.spacing, lineColor: try color(p.lineColor),
                   backgroundColor: try color(p.backgroundColor))
    }

    // The strings below are fixed by docs/format.md. They equal today's rawValues; if a rawValue ever changes,
    // map it here explicitly.
    static func element(_ e: CanvasElement) -> ElementDTO {
        switch e {
        case .stroke(let s):
            ElementDTO(type: "stroke", id: s.id, tool: s.tool.rawValue, penStyle: s.penStyle.rawValue, lineStyle: s.lineStyle == .solid ? nil : s.lineStyle.rawValue, color: hex(s.color), width: s.width,
                       points: s.points.map { [$0.x, $0.y, $0.pressure, $0.altitude, $0.azimuth, $0.timeOffset] },
                       startedAt: s.startedAt.map { date($0) })
        case .text(let t):
            ElementDTO(type: "text", id: t.id, color: hex(t.color), frame: rect(t.frame), text: t.text, fontSize: t.fontSize, fillColor: t.fillColor.map(hex),
                       runs: t.runs.isEmpty ? nil : t.runs.map(run))
        case .image(let i):
            ElementDTO(type: "image", id: i.id, frame: rect(i.frame), asset: i.assetID)
        }
    }

    /// nil for an element type this build doesn't know (skipped, per the spec). Unknown tools read as pen,
    /// unknown pen styles as fountain. Missing trailing point values take their defaults.
    static func element(_ d: ElementDTO, id: UUID, asset: (String) -> String) throws -> CanvasElement? {
        func need<T>(_ v: T?, _ name: String) throws -> T {
            guard let v else { throw ExportError.invalidBundle("\(d.type) without \(name)") }
            return v
        }
        switch d.type {
        case "stroke":
            let points = try need(d.points, "points").map { p -> StrokePoint in
                guard p.count >= 2 else { throw ExportError.invalidBundle("point needs x and y") }
                return StrokePoint(x: p[0], y: p[1], pressure: p.count > 2 ? p[2] : 1, altitude: p.count > 3 ? p[3] : .pi / 2,
                                   azimuth: p.count > 4 ? p[4] : 0, timeOffset: p.count > 5 ? p[5] : 0)
            }
            return .stroke(Stroke(id: id, tool: InkTool(rawValue: d.tool ?? "") ?? .pen, color: try color(need(d.color, "color")),
                                  width: try need(d.width, "width"), points: points, penStyle: PenStyle(rawValue: d.penStyle ?? "") ?? .fountain,
                                  lineStyle: LineStyle(rawValue: d.lineStyle ?? "") ?? .solid,
                                  startedAt: d.startedAt.flatMap { date($0) }))
        case "text":
            return .text(TextElement(id: id, frame: try rect(need(d.frame, "frame")), text: try need(d.text, "text"),
                                     fontSize: d.fontSize ?? 17, color: try color(d.color ?? "#000000FF"), fillColor: try d.fillColor.map(color),
                                     runs: try (d.runs ?? []).map(run)))
        case "image":
            let a = try need(d.asset, "asset")
            guard isAssetID(a) else { throw ExportError.invalidBundle("bad asset id") }
            return .image(ImageElement(id: id, frame: try rect(need(d.frame, "frame")), assetID: asset(a)))
        default:
            return nil
        }
    }

    // MARK: Reading a bundle

    static func load<T: Decodable>(_ t: T.Type, _ url: URL, _ path: String) throws -> T {
        guard let file = try bundleFile(url, path), let data = try Layout.readIfExists(file) else {
            throw ExportError.invalidBundle("missing \(path)")
        }
        do { return try decoder().decode(t, from: data) } catch { throw ExportError.invalidBundle("unreadable \(path)") }
    }

    /// Validates the header first, so a newer bundle is refused rather than misread (like ADR-005).
    static func readManifest(_ url: URL) throws -> Manifest {
        struct Header: Decodable { var format: String; var formatVersion: Int }
        let header = try load(Header.self, url, "manifest.json")
        guard header.format == formatName else { throw ExportError.invalidBundle("not a Margin export") }
        guard header.formatVersion <= formatVersion else {
            throw ExportError.unsupportedFormatVersion(found: header.formatVersion, supported: formatVersion)
        }
        let manifest = try load(Manifest.self, url, "manifest.json")
        guard (0...100_000).contains(manifest.pageCount) else { throw ExportError.invalidBundle("bad pageCount") }
        return manifest
    }

    /// An optional side file (`audio.json`, `cards.json`); a newer one is refused.
    static func loadOptional<T: Decodable>(_ t: T.Type, _ url: URL, _ path: String, version: (T) -> Int) throws -> T? {
        guard try bundleFile(url, path) != nil else { return nil }
        let value = try load(t, url, path)
        guard version(value) <= formatVersion else { throw ExportError.unsupportedFormatVersion(found: version(value), supported: formatVersion) }
        return value
    }

    /// Step 1 of `LibraryStore.importBundle` (ADR-023), off the main actor: everything that reads the bundle.
    /// Pages and ids are new; tags stay names (matching them needs the library). Nothing is stamped yet.
    struct PreparedImport: Sendable {
        var notebook: Notebook
        var pages: [(PageInfo, PageContent?)]
        var notebookTags: [String]
        var pageTags: [[String]]
        var recordings: [AudioRecording]
        /// Stamps are set on the main actor.
        var cards: [CardState]
        /// Page numbers marked `unreadable` in the bundle; they import blank.
        var unreadablePages: [Int]
        /// Assets the manifest says are included but that aren't there.
        var missingFiles: Int
        /// `ImportResult.unreadableFiles` and `partialPages` (`salvage`).
        var unreadableFiles: [String]
        var partialPages: [Int]
    }

    /// Reads and checks the bundle and copies its assets into `staging/assets` (streamed and re-hashed, never
    /// trusted by name). Decodes one page at a time, calls `progress(done, total)` after each, and stops at the
    /// next page on Task cancellation. `staging` must not exist yet; the caller removes it on any error.
    /// `async` and not main-actor isolated, so it runs on a worker thread.
    /// `salvage`: as in `LibraryStore.importBundle`.
    static func prepareImport(bundle url: URL, notebookID: UUID, staging: URL, salvage: Bool = false,
                              progress: @Sendable (_ done: Int, _ total: Int) -> Void) async throws -> PreparedImport {
        let manifest = try readManifest(url)
        let m = manifest.notebook
        var unreadableFiles: [String] = []
        /// With `salvage`, `spare` for a value that is damaged, and `damaged` is set.
        func kept<T>(_ damaged: inout Bool, else spare: T, _ value: () throws -> T) throws -> T {
            do { return try value() } catch ExportError.invalidBundle(_) where salvage { damaged = true; return spare }
        }
        func side<T: Decodable>(_ t: T.Type, _ path: String, version: (T) -> Int) throws -> T? {
            do { return try loadOptional(t, url, path, version: version) } catch ExportError.invalidBundle(_) where salvage {
                unreadableFiles.append(path)
                return nil
            }
        }
        let timeline = try side(TimelineDTO.self, "audio.json") { $0.formatVersion }
        let deck = try side(DeckDTO.self, "cards.json") { $0.formatVersion }
        var notebook = Notebook(id: notebookID, title: m.title, defaultPageSize: try size(m.defaultPageSize),
                                defaultPaper: try paper(m.defaultPaper), coverColor: try color(m.coverColor),
                                createdAt: date(m.createdAt) ?? .now)
        notebook.isFavorite = m.favorite

        try Layout.createPackage(staging)
        var assets: [String: AssetRef.ID] = [:], missing = 0
        for a in manifest.assets where a.included && isAssetID(a.id) {
            guard let kind = AssetRef.Kind(rawValue: a.kind) else { continue }
            try Task.checkCancellation()
            guard let src = try bundleFile(url, "assets/\(a.id)") else { missing += 1; continue }
            let stored = try Layout.storeAsset(fileAt: src, kind: kind, in: staging).id
            if salvage, stored != a.id { unreadableFiles.append("assets/\(a.id)") }   // kept, but not what was exported
            assets[a.id] = stored
        }

        // New ids by position, so a bundle with a repeated page id still gets distinct pages. Links to pages of
        // this notebook are remapped after the loop, once every old id is known.
        var pages: [(PageInfo, PageContent?)] = [], oldIDs: [UUID] = [], pageTags: [[String]] = [], unreadable: [Int] = [], partial: [Int] = []
        func readPage(_ i: Int) throws {
            var damaged = false
            let p = try load(PageDTO.self, url, "pages/\(i + 1).json")
            guard p.formatVersion <= formatVersion else {
                throw ExportError.unsupportedFormatVersion(found: p.formatVersion, supported: formatVersion)
            }
            var info = PageInfo(
                size: try kept(&damaged, else: notebook.defaultPageSize) { try size(p.size) },
                paper: try kept(&damaged, else: notebook.defaultPaper) { try paper(p.paper) },
                pdfBacking: p.pdf.flatMap { pdf in assets[pdf.asset].map { PDFPageRef(assetID: $0, pageIndex: pdf.pageIndex, rotation: pdf.rotation ?? 0) } },
                createdAt: .now,
                links: try p.links.compactMap { l in
                    try kept(&damaged, else: nil) {
                        PageLink(rect: try rect(l.rect), target: LinkTarget(notebookID: l.target.notebookID, pageID: l.target.pageID,
                                                                            rect: try l.target.rect.map(rect)))
                    }
                })
            info.bookmark = p.bookmark
            let elements = try p.elements.compactMap { e in
                try kept(&damaged, else: nil) { try element(e, id: UUID(), asset: { assets[$0] ?? $0 }) }
            }
            if p.unreadable == true { unreadable.append(i + 1) } else if damaged { partial.append(i + 1) }
            pages.append((info, elements.isEmpty ? nil : PageContent(pageID: info.id, elements: elements)))
            oldIDs.append(p.id)
            pageTags.append(p.tags)
        }
        var lost = 0
        for i in 0..<manifest.pageCount {
            try Task.checkCancellation()
            do { try readPage(i) } catch let error as ExportError {
                guard salvage, case .invalidBundle = error else { throw error }
                // The disk with the backup is gone.
                guard try bundleFile(url, "manifest.json") != nil else { throw error }
                lost += 1
                unreadable.append(i + 1)
                pages.append((PageInfo(size: notebook.defaultPageSize, paper: notebook.defaultPaper), nil))
                oldIDs.append(UUID())
                pageTags.append([])
            }
            progress(i + 1, manifest.pageCount)
        }
        let pageIDs = Dictionary(zip(oldIDs, pages.map(\.0.id)), uniquingKeysWith: { a, _ in a })
        for i in pages.indices {
            pages[i].0.links = pages[i].0.links.map { l in
                guard l.target.notebookID == m.id else { return l }
                var l = l
                l.target = LinkTarget(notebookID: notebookID, pageID: l.target.pageID.flatMap { pageIDs[$0] }, rect: l.target.rect)
                return l
            }.sorted { UUID.precedes($0.id, $1.id) }
        }

        // Recordings whose audio file came with the bundle. Strokes keep `startedAt`, so replay lines up again.
        var recordingsDamaged = false, cardsDamaged = false
        let recordings = (timeline?.recordings ?? []).compactMap { r -> AudioRecording? in
            let start = date(r.startedAt), whole = r.duration.isFinite && r.duration >= 0
            // A missing file is counted in `missing`; one the manifest doesn't know is a damaged name.
            if start == nil || !whole || !manifest.assets.contains(where: { $0.id == r.asset }) { recordingsDamaged = true }
            guard let asset = assets[r.asset], salvage || (start != nil && whole) else { return nil }
            return AudioRecording(assetID: asset, startedAt: start ?? notebook.createdAt, duration: whole ? r.duration : 0, pauses: r.pauses ?? [], title: r.title)
        }
        // Flashcards with their schedules; sources follow the new page ids. Untrusted numbers are clamped.
        let cards = try (deck?.cards ?? []).map { c -> CardState in
            // The words matter most: with `salvage`, a card with a damaged date is due now.
            func when(_ s: String) throws -> Date {
                try kept(&cardsDamaged, else: .now) {
                    guard let date = date(s) else { throw ExportError.invalidBundle("bad card date") }
                    return date
                }
            }
            let created = try when(c.createdAt), due = try when(c.review.due)
            let source = try c.source.flatMap { s -> CardSource? in
                guard s.page >= 1, s.page <= pages.count else { return nil }
                return CardSource(pageID: pages[s.page - 1].0.id, rect: try kept(&cardsDamaged, else: nil) { try s.rect.map { try rect($0) } })
            }
            var state = CardState(card: Card(front: c.front, back: c.back, source: source, createdAt: created))
            state.review.due = due
            state.review.interval = c.review.interval.isFinite ? max(c.review.interval, 0) : 0
            state.review.ease = c.review.ease.isFinite ? max(c.review.ease, 1.3) : 2.5
            state.review.repetitions = max(c.review.repetitions, 0)
            state.review.lapses = max(c.review.lapses, 0)
            state.review.lastReviewedAt = c.review.lastReviewedAt.flatMap { date($0) }
            return state
        }
        if salvage {
            if recordingsDamaged { unreadableFiles.append("audio.json (part)") }
            if cardsDamaged { unreadableFiles.append("cards.json (part)") }
            // Nothing left to save.
            if lost > 0, lost == manifest.pageCount, recordings.isEmpty, cards.isEmpty { throw ExportError.invalidBundle("no page can be read") }
        }
        // A notebook always has a page: with none, the editor has nothing to show. A blank one rather than an error, so a
        // backup of such a notebook still brings back its recordings and cards. After the cards: none came from this page.
        if pages.isEmpty {
            pages.append((PageInfo(size: notebook.defaultPageSize, paper: notebook.defaultPaper), nil))
            pageTags.append([])
        }
        return PreparedImport(notebook: notebook, pages: pages, notebookTags: m.tags, pageTags: pageTags,
                              recordings: recordings, cards: cards, unreadablePages: unreadable, missingFiles: missing,
                              unreadableFiles: unreadableFiles, partialPages: partial)
    }

    /// A file inside the bundle (resolved), or nil if missing. Bundles arrive from AirDrop, mail and Files, so a link
    /// that leaves the bundle, or anything that isn't a regular file (a FIFO would hang the read), is refused.
    static func bundleFile(_ bundle: URL, _ path: String) throws -> URL? {
        let url = bundle.appending(path: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let real = url.resolvingSymlinksInPath()
        guard real.path.hasPrefix(bundle.resolvingSymlinksInPath().path + "/"),
              (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { throw ExportError.invalidBundle("\(path) is not a plain file inside the bundle") }
        return real
    }
}

public enum ExportError: Error, Equatable, Sendable {
    /// Empty, or outside the notebook's pages.
    case invalidPageRange
    /// Written by a newer app. Refused rather than misread.
    case unsupportedFormatVersion(found: Int, supported: Int)
    case invalidBundle(String)
    /// A Margin bundle always holds the whole notebook (its recordings, cards and PDFs can't be split by page).
    case restrictedBundle
}
