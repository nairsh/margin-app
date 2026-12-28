import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The V3.5 export sheet's choices (N13, M10), turned into exporter input here so the app stays thin.

/// The format cards in the sheet, in Figma order.
public enum ExportKind: String, CaseIterable, Sendable {
    /// Flattened vector PDF.
    case pdf
    /// One PNG per page.
    case image
    /// The open `.marginexport` folder: editable, keeps everything.
    case bundle

    /// Whether the page template (paper pattern) can be left out. The Margin file always keeps everything.
    public var offersPaperOption: Bool { self == .pdf || self == .image }
    /// Whether some pages can be exported alone. A Margin file always has every page: its recordings, flashcards
    /// and original PDFs belong to the whole notebook and would expose pages left out.
    public var allowsPageSubset: Bool { self != .bundle }
}

/// Which pages to export.
public enum ExportPageScope: Hashable, Sendable {
    case all
    case current
    /// Typed by the person, like "1-3, 7" (page numbers from 1).
    case range(String)
    /// Pages chosen in Manage pages (T5).
    case selected
}

public enum ExportOptionError: Error, Equatable, Sendable {
    case emptyRange
    /// A part that isn't a number or "a-b", as typed.
    case invalidRangePart(String)
    /// A page number past the end (or 0).
    case pageOutOfRange(Int, pageCount: Int)
    case noCurrentPage
    case nothingSelected

    /// One line for the sheet.
    public var message: String {
        switch self {
        case .emptyRange: "Type the pages to export, like 1-3, 7."
        case .invalidRangePart(let part): "“\(part)” isn't a page or a range like 1-3."
        case .pageOutOfRange(let n, let count): count == 1 ? "Page \(n) doesn't exist. This notebook has 1 page."
            : "Page \(n) doesn't exist. This notebook has \(count) pages."
        case .noCurrentPage: "There is no current page to export."
        case .nothingSelected: "No pages are selected."
        }
    }
}

public enum ExportPageRange {
    /// Page indices (from 0), sorted and without repeats, for text like "1-3, 7" or "5–2; 9" (page numbers from 1).
    /// Commas, semicolons and spaces separate parts; "-", "–" and "—" make a range; a reversed range is accepted.
    static func parse(_ text: String, pageCount: Int) throws(ExportOptionError) -> [Int] {
        var indices = Set<Int>()
        func number(_ s: Substring, _ part: String) throws(ExportOptionError) -> Int {
            guard let n = Int(s.trimmingCharacters(in: .whitespaces)) else { throw .invalidRangePart(part) }
            guard n >= 1, n <= pageCount else { throw .pageOutOfRange(n, pageCount: pageCount) }
            return n - 1
        }
        // "1 - 3" splits into "1", "-", "3": join a lone dash back onto its neighbours, but only within one
        // comma/semicolon group, so "1,-5" stays "1" and an incomplete "-5" (rejected), never the range 1-5.
        var joined: [String] = []
        for group in text.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            var inGroup: [String] = []
            for part in group.split(separator: " ").map(String.init) {
                if let last = inGroup.last, last.last.map(isDash) == true || (part.first.map(isDash) == true) {
                    inGroup[inGroup.count - 1] = last + part
                } else { inGroup.append(part) }
            }
            joined += inGroup
        }
        for part in joined {
            let ends = part.split(omittingEmptySubsequences: false, whereSeparator: isDash)
            switch ends.count {
            case 1: indices.insert(try number(ends[0], part))
            case 2:
                let a = try number(ends[0], part), b = try number(ends[1], part)
                indices.formUnion(min(a, b)...max(a, b))
            default: throw .invalidRangePart(part)
            }
        }
        guard !indices.isEmpty else { throw .emptyRange }
        return indices.sorted()
    }

    private static func isDash(_ c: Character) -> Bool { c == "-" || c == "–" || c == "—" }

    /// The page ids to export, in notebook order; nil = the whole notebook.
    public static func pageIDs(for scope: ExportPageScope, pages: [UUID], current: UUID?, selected: [UUID]?) throws(ExportOptionError) -> [UUID]? {
        switch scope {
        case .all: return nil
        case .current:
            guard let current, pages.contains(current) else { throw .noCurrentPage }
            return [current]
        case .selected:
            let chosen = Set(selected ?? [])
            let ids = pages.filter(chosen.contains)
            guard !ids.isEmpty else { throw .nothingSelected }
            return ids
        case .range(let text):
            return try parse(text, pageCount: pages.count).map { pages[$0] }
        }
    }
}

public enum ExportFileName {
    /// "Math Notes.pdf": the title with the format's extension (`bundle` → ".marginexport"; `image` → ".png" for one
    /// page, otherwise a folder with no extension).
    public static func suggested(title: String, kind: ExportKind, pageCount: Int) -> String {
        let base = clean(title)
        guard let ext = fileExtension(kind, pageCount: pageCount) else { return base }
        return "\(base).\(ext)"
    }

    /// What the person typed, made safe: no path separators or colons, no leading dot, at most 120 characters,
    /// the title when empty, and the right extension (a typed ".pdf" is kept, a wrong one is replaced, e.g. a
    /// name suggested for PDF and then switched to Image).
    public static func resolve(_ typed: String, title: String, kind: ExportKind, pageCount: Int) -> String {
        var base = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = ["pdf", "png", ExportFormat.bundleExtension, "md"]
        if let dot = base.lastIndex(of: "."), known.contains(base[base.index(after: dot)...].lowercased()) {
            base = String(base[..<dot])
        }
        base = base.trimmingCharacters(in: .whitespaces).isEmpty ? clean(title) : clean(base)
        guard let ext = fileExtension(kind, pageCount: pageCount) else { return base }
        return "\(base).\(ext)"
    }

    static func fileExtension(_ kind: ExportKind, pageCount: Int) -> String? {
        switch kind {
        case .pdf: "pdf"
        case .image: pageCount == 1 ? "png" : nil
        case .bundle: ExportFormat.bundleExtension
        }
    }

    /// Slashes and colons become "-", a leading dot is replaced, at most 120 characters; "Notebook" when empty.
    static func clean(_ name: String) -> String {
        var base = fitting(name.map { $0 == "/" || $0 == ":" || $0 == "\\" ? "-" : $0 }.prefix(120))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasPrefix(".") { base = "-" + base.dropFirst() }
        return base.isEmpty ? "Notebook" : base
    }

    /// The characters that fit in a file name: 255 bytes on most disks, and `writeAtomically` adds about 55 to it, " 2"
    /// and the like not counted. 100 characters of Chinese are 300 bytes. Accents are counted apart, as Apple's file
    /// functions write them.
    /// Control characters are replaced: C file functions end a path at the character 0, so the file could be looked for in
    /// the wrong place, and other disks refuse the rest.
    static func fitting(_ name: some Sequence<Character>) -> String {
        var bytes = 0
        return String(name.lazy.map { c -> Character in
            c.isNewline ? " " : c.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "-" : c
        }.prefix {
            bytes += String($0).decomposedStringWithCanonicalMapping.utf8.count
            return bytes <= 190
        })
    }
}

extension PageInfo {
    /// Lines, dots or a grid show on this page, so an export can leave them out. An imported PDF's pages have none.
    public var showsPaperTemplate: Bool { paper.pattern != .blank }
}

extension ExportSource {
    /// The same pages with blank paper: lines, dots and grids are left out, the paper colour stays. PDF
    /// backgrounds, ink, text and images are unchanged ("Include page template" off).
    public func withoutPaperTemplate() -> ExportSource {
        var notebook = notebook
        let modified = notebook.modifiedAt
        for page in notebook.pages where page.paper.pattern != .blank {
            var changed = page
            changed.paper.pattern = .blank
            notebook.updatePage(changed)
        }
        notebook.modifiedAt = modified
        return ExportSource(notebook: notebook, packageURL: packageURL, tagNames: tagNames, folderNames: folderNames,
                            notebookTitles: notebookTitles, originalPageNumbers: originalPageNumbers)
    }
}

extension NotebookExporter {
    /// One PNG per page, `maxPixelSize` on the longer side. One page: writes `<name>.png`; more: a folder `<name>`
    /// with "Page 01.png", …, numbered by position in the export. Written through a hidden temp sibling like the
    /// other exports, so cancelling or failing leaves nothing at the destination. Returns the file or folder.
    /// `onUnreadablePage` as in `exportPDF`: set, a damaged page is exported with only its paper and background.
    @discardableResult
    public static func exportImages(_ source: ExportSource, named name: String, into directory: URL, maxPixelSize: Int = 2048,
                                    progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in },
                                    onUnreadablePage: UnreadablePageHandler? = nil) async throws -> URL {
        let pages = source.notebook.pages
        guard !pages.isEmpty else { throw ExportError.invalidPageRange }
        let pdfs = PDFPageRenderer(capacity: 2)
        func render(_ i: Int, to url: URL) throws {
            try Task.checkCancellation()
            let page = pages[i]
            let content = try readPage(source, page, number: i + 1, onUnreadablePage) ?? PageContent(pageID: page.id)
            try autoreleasepool {
                var safe = page
                safe.size = PageSize(width: mediaBox(page).width, height: mediaBox(page).height)
                guard let image = PageRenderer.thumbnail(page: safe, content: content, maxPixelSize: maxPixelSize,
                                                         image: { loadImage(source.assetURL($0)) },
                                                         pdf: { try? pdfs.document($0, at: source.assetURL($0)) }),
                      let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
                CGImageDestinationAddImage(out, image, nil)
                guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
            }
            progress(i + 1, pages.count)
        }
        if pages.count == 1 {
            let url = directory.appending(path: "\(ExportFileName.clean(name)).png")
            try writeAtomically(to: url) { try render(0, to: $0) }
            return url
        }
        let folder = directory.appending(path: ExportFileName.clean(name), directoryHint: .isDirectory)
        let digits = max(2, String(pages.count).count)
        try writeAtomically(to: folder) { tmp in
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false)
            for i in pages.indices {
                let number = String(repeating: "0", count: digits - String(i + 1).count) + String(i + 1)
                try render(i, to: tmp.appending(path: "Page \(number).png"))
            }
        }
        return folder
    }
}
