import CryptoKit
import Foundation

/// Extracts text from pages and keeps the `SearchIndex` up to date. Takes value types only, so it runs
/// in any background task; never pass it the `@MainActor` document.
public struct SearchIndexer: Sendable {
    /// Part of every content hash. Bump it when extraction improves, so every page is extracted again.
    /// 2: OCR keeps Vision's 2nd and 3rd readings as hidden alternates (ADR-026).
    static let version = "2"
    /// The same for typed text alone, so a change to it doesn't read all handwriting again.
    /// 2: a word's box is where the page draws it, not a guess (THE-111).
    static let typedVersion = "2"

    public let index: SearchIndex
    let pdf: PDFPageRenderer
    /// Part of every launch checkpoint (`stamp`). Tests change it to simulate a version bump.
    var checkpointVersion = "\(Self.version).\(Self.typedVersion)"
    /// Reads a page's ink. Tests replace it: Vision needs a Mac and takes a while.
    var readInk: @Sendable (PageInfo, PageContent) async throws -> [IndexedWord] = {
        try await HandwritingRecognizer.recognize(page: $0, content: $1)
    }

    public init(index: SearchIndex, pdf: PDFPageRenderer = PDFPageRenderer(capacity: 1)) {
        self.index = index
        self.pdf = pdf
    }

    #if DEBUG
    /// Seeds recognised words with the real ink fingerprint, so UI fixtures exercise the normal read path
    /// without running Vision or having their words replaced by the first indexing pass.
    public func seedHandwriting(notebookID: UUID, page: PageInfo, content: PageContent, words: [IndexedWord]) throws {
        guard let hash = Self.hash(.handwriting, page: page, content: content) else { return }
        try index.upsert(notebookID: notebookID, pageID: page.id, source: .handwriting, words: words, hash: hash)
    }
    #endif

    /// Indexes the notebook's title. Returns false when the stored title already matches.
    @discardableResult
    func indexTitle(notebookID: UUID, title: String) throws -> Bool {
        let hash = Self.digest([Self.version, title])
        guard try index.hash(notebookID: notebookID, pageID: nil, source: .title) != hash else { return false }
        try index.upsert(notebookID: notebookID, pageID: nil, source: .title, words: Self.titleWords(title), hash: hash)
        return true
    }

    struct PageResult {
        /// Rows were stored or dropped.
        var changed = false
        /// Text recognition ran on the ink.
        var readInk = false
        /// The ink changed but wasn't read (`inkCanWait`). The page isn't done: its old words are still in the index.
        var inkWaits = false
    }

    /// Indexes the page's typed text, bookmark title, handwriting and PDF text. Each source is skipped when its
    /// content hash matches what is stored, so a typed edit never re-runs OCR. Handwriting or PDF content the index
    /// has read before (`SearchIndex.reuseOCR`) gets those words without OCR.
    /// `pdfURL` is the backing PDF's asset file (`NotebookDocument.assetURL`), nil when there is none.
    ///
    /// Cancel the previous call for the same page before starting a new one: a cancelled call never writes,
    /// so slow OCR of old ink can't overwrite newer results.
    ///
    /// `inkCanWait`: leave ink that needs text recognition for a later call. Everything cheap is still brought up to
    /// date, also ink whose words are already known. A page with no handwriting in the index never waits: nothing of
    /// it could be found (first ink, or back from Recently Deleted).
    @discardableResult
    func indexPage(notebookID: UUID, page: PageInfo, content: PageContent, pdfURL: URL?, inkCanWait: Bool = false) async throws -> PageResult {
        var result = PageResult()
        for source in [SearchSource.typed, .bookmark, .handwriting, .pdf] {
            let hash = Self.hash(source, page: page, content: content)
            let stored = try index.hash(notebookID: notebookID, pageID: page.id, source: source)
            guard hash != stored else { continue }
            guard let hash else {
                result.changed = true
                try index.remove(notebookID: notebookID, pageID: page.id, source: source)
                continue
            }
            // Content OCR has read before (an undone delete or ink edit, a duplicated page): its words, without Vision.
            // Like every write here, only while not cancelled.
            try Task.checkCancellation()
            if try index.reuseOCR(notebookID: notebookID, pageID: page.id, source: source, hash: hash) {
                result.changed = true
                continue
            }
            if source == .handwriting && inkCanWait && stored != nil {
                result.inkWaits = true
                continue
            }
            result.changed = true
            let words: [IndexedWord]
            switch source {
            case .typed:
                words = content.elements.flatMap { element -> [IndexedWord] in
                    if case .text(let t) = element { t.searchWords } else { [] }
                }
            case .bookmark:
                words = Self.titleWords(page.bookmark)
            case .handwriting:
                words = try await readInk(page, content)
                result.readInk = true
            case .pdf:
                guard let ref = page.pdfBacking, let pdfURL else { continue }
                let image = try pdf.preview(ref, assetURL: pdfURL, maxPixelSize: HandwritingRecognizer.pixelSize(page.size))
                words = try await HandwritingRecognizer.recognize(image, pageSize: page.size)
            case .title:
                continue
            }
            try Task.checkCancellation()
            try index.upsert(notebookID: notebookID, pageID: page.id, source: source, words: words, hash: hash)
        }
        return result
    }

    /// The strokes text recognition reads, the ones `hash(.handwriting)` covers, each with a fingerprint of its shape
    /// (for this launch only): a moved or resized stroke keeps its id, but its word is somewhere else.
    static func inkStrokes(_ content: PageContent) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for case .stroke(let s) in content.elements where s.tool != .highlighter {
            var h = Hasher()
            for p in s.points { h.combine(p.x); h.combine(p.y) }
            out[s.id] = h.finalize()
        }
        return out
    }

    /// Fingerprint of what `source` would read from the page; nil when it has nothing to read.
    /// Colour and highlighter strokes are left out, since they don't change what OCR sees.
    static func hash(_ source: SearchSource, page: PageInfo, content: PageContent) -> String? {
        var parts = [version, source.rawValue]
        switch source {
        case .title:
            return nil
        case .typed:
            let texts = content.elements.compactMap { if case .text(let t) = $0 { t } else { nil } }
            guard !texts.isEmpty else { return nil }
            parts.append(typedVersion)
            for t in texts {
                parts += ["\(t.frame)", "\(t.fontSize)", t.text]
                // What moves letters: not colours, underlines and the like.
                for r in t.runs where r.bold || r.italic || r.font != nil || r.fontSize != nil || r.align != nil {
                    parts.append("\(r.start) \(r.length) \(r.bold) \(r.italic) \(r.font ?? "") \(r.fontSize ?? 0) \(r.align?.rawValue ?? "")")
                }
            }
        case .handwriting:
            var sha = SHA256()
            var hasInk = false
            for element in content.elements {
                guard case .stroke(let s) = element, s.tool != .highlighter else { continue }
                if !hasInk {
                    hasInk = true
                    for part in [version, source.rawValue, "\(page.size)"] { sha.update(part) }
                }
                var widthBits = s.width.bitPattern.littleEndian
                withUnsafeBytes(of: &widthBits) { sha.update(bufferPointer: $0) }
                sha.update(s.penStyle.rawValue)
                sha.update(data: [StrokePointCodec.version])
                s.points.withUnsafeBytes { sha.update(bufferPointer: $0) }
                sha.update(data: [0])
            }
            guard hasInk else { return nil }
            return sha.finalize().hex
        case .pdf:
            guard let ref = page.pdfBacking else { return nil }
            parts += [ref.assetID, "\(ref.pageIndex)", "\(page.size)"]
            // A half turn keeps the size, so the turn itself is part of the hash (ADR-028). Only when set: an unturned
            // page keeps the hash it had, and isn't read again.
            if ref.rotation != 0 { parts.append("turn \(ref.rotation)") }
        case .bookmark:
            // Not bookmarked, or untitled (""): no text, so no row.
            guard let title = page.bookmark, !titleWords(title).isEmpty else { return nil }
            parts.append(title)
        }
        return digest(parts)
    }

    /// The words of a notebook or bookmark title. They have no place on the page, so their boxes are `.zero`.
    static func titleWords(_ title: String?) -> [IndexedWord] {
        guard let title else { return [] }
        return title.split(whereSeparator: \.isWhitespace).map { IndexedWord(text: String($0), rect: .zero) }
    }

    static func digest(_ parts: [String]) -> String {
        var sha = SHA256()
        for part in parts { sha.update(part) }
        return sha.finalize().hex
    }

    /// The launch checkpoint of a page (`SearchIndex.setCheckpoints`), what was last read for it: indexer version, the page fields the hashes use (size, PDF backing,
    /// bookmark title), and the page file's modification time (ns), size and inode ("none" when there is no file yet).
    /// ponytail: a file replaced by one with the same mtime, size and inode (a hand restore that keeps times) is
    /// missed until the page changes or `checkpointVersion` is bumped; hash the file bytes if that ever matters.
    func stamp(page: PageInfo, file: URL) -> String {
        func stat(_ url: URL) -> String? {
            var st = Darwin.stat()
            guard lstat(url.path, &st) == 0 else { return nil }
            return "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec) \(st.st_size) \(st.st_ino)"
        }
        var disk = stat(file) ?? "none"
        if let delta = stat(PageCodec.deltaURL(for: file)) { disk += "+d:" + delta }
        // The PDF's turn lives in notebook.json too (ADR-028); added only when set, like the bookmark below.
        var pdf = "-"
        if let ref = page.pdfBacking {
            pdf = "\(ref.assetID)#\(ref.pageIndex)"
            if ref.rotation != 0 { pdf += "@\(ref.rotation)" }
        }
        // A bookmark lives in notebook.json, not the page file, so its title is part of the stamp. Added only when
        // set, so a page without one keeps the stamp it had before bookmarks were indexed.
        var mark = ""
        if let title = page.bookmark { mark = " bookmark:" + Self.digest([title]) }
        return "\(checkpointVersion) \(page.size) \(pdf) \(disk)\(mark)"
    }
}

private extension SHA256 {
    /// Adds `text`, with a zero byte after it so "ab" + "c" differs from "a" + "bc".
    mutating func update(_ text: String) {
        var copy = text
        copy.withUTF8 { update(bufferPointer: UnsafeRawBufferPointer($0)) }
        update(data: [0])
    }
}
