import CoreGraphics
import Foundation
import Vision

extension TextElement {
    #if os(Linux)
    /// Words with estimated boxes, only for the Linux test build, which has no CoreText: every letter 0.5 em wide and
    /// every line 1.2 em tall, wrapped at the frame's width and at newlines.
    var searchWords: [IndexedWord] {
        let em = CGFloat(fontSize.isFinite && fontSize > 0 ? fontSize : 17)
        let charWidth = em * 0.5, lineHeight = em * 1.2
        var words: [IndexedWord] = []
        var y = frame.minY
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var x = frame.minX
            for word in line.split(whereSeparator: \.isWhitespace) {
                let width = CGFloat(word.count) * charWidth
                if x > frame.minX, x + width > frame.maxX {
                    x = frame.minX
                    y += lineHeight
                }
                words.append(IndexedWord(text: String(word), rect: CGRect(x: x, y: y, width: min(width, frame.width), height: lineHeight)))
                x += width + charWidth
            }
            y += lineHeight
        }
        return words
    }
    #else
    /// The words where the page draws them, with boxes in page points.
    var searchWords: [IndexedWord] {
        let words = text.split(whereSeparator: \.isWhitespace)
        let boxes = PageRenderer.boxes(of: words.map { NSRange($0.startIndex..<$0.endIndex, in: text) }, in: self)
        return zip(words, boxes).map { IndexedWord(text: String($0), rect: $1) }
    }
    #endif
}

/// On-device text recognition with Vision. Used for handwriting (strokes rendered alone) and for PDF pages.
enum HandwritingRecognizer {
    /// Recognition runs at about 2 pixels per point, capped so huge pages can't allocate gigabytes.
    static func pixelSize(_ size: PageSize) -> Int {
        let side = max(size.width, size.height)
        return side.isFinite && side > 0 ? min(4096, max(1, Int(side * 2))) : 0
    }

    /// Words written on the page, with boxes in page points. Highlighter strokes are ignored and every
    /// other stroke is drawn opaque black on white, without paper lines or the PDF, so only ink is read.
    static func recognize(page: PageInfo, content: PageContent) async throws -> [IndexedWord] {
        guard let image = inkImage(content.elements, size: page.size) else { return [] }
        return try await recognize(image, pageSize: page.size)
    }

    /// The strokes among `elements` alone, black on white, without highlighters; nil when there are none.
    static func inkImage(_ elements: [CanvasElement], size: PageSize) -> CGImage? {
        let ink = elements.compactMap { element -> CanvasElement? in
            guard case .stroke(var s) = element, s.tool != .highlighter else { return nil }
            s.tool = .pen
            s.color = .black
            return .stroke(s)
        }
        guard !ink.isEmpty else { return nil }
        let page = PageInfo(size: size, paper: .blank)
        return PageRenderer.thumbnail(page: page, content: PageContent(pageID: page.id, elements: ink), maxPixelSize: pixelSize(size))
    }

    /// Words in `image`, which shows a whole page of `pageSize` points. Runs on a background queue.
    /// Honours task cancellation: Vision is stopped mid-run and `CancellationError` is thrown.
    static func recognize(_ image: CGImage, pageSize: PageSize) async throws -> [IndexedWord] {
        try await inBackground(.utility) { try recognizeNow(image, pageSize: pageSize, request: $0) }
    }

    private static func inBackground(_ qos: DispatchQoS.QoSClass,
                                     _ read: @escaping @Sendable (Request) throws -> [IndexedWord]) async throws -> [IndexedWord] {
        let request = Request()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: qos).async { continuation.resume(with: Result { try read(request) }) }
            }
        } onCancel: {
            request.cancel()
        }
    }

    /// One Vision request that can be cancelled from any thread, including before it starts.
    final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private let request = VNRecognizeTextRequest()

        func cancel() { lock.withLock { cancelled = true; request.cancel() } }

        /// Runs Vision on `image`. Throws `CancellationError` when cancelled before, during or right after the run,
        /// so a cancelled run's results are never used.
        func perform(_ image: CGImage) throws -> [VNRecognizedTextObservation] {
            try lock.withLock {
                if cancelled { throw CancellationError() }
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
            }
            do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch {
                if lock.withLock({ cancelled }) { throw CancellationError() }
                throw error
            }
            if lock.withLock({ cancelled }) { throw CancellationError() }
            return request.results ?? []
        }
    }

    /// Like `recognize(_:pageSize:)`, but one entry per Vision text line: its whole string, punctuation included,
    /// and the line's box in points. Convert to Text uses it (ADR-027), so "milk, eggs." keeps its comma and stop.
    static func recognizeLines(_ image: CGImage, pageSize: PageSize) async throws -> [IndexedWord] {
        try await inBackground(.userInitiated) { request in
            try request.perform(image).compactMap { observation in
                guard let text = observation.topCandidates(1).first?.string.trimmed, !text.isEmpty else { return nil }
                return IndexedWord(text: text, rect: pageRect(observation.boundingBox, pageSize))
            }
        }
    }

    /// Vision boxes are normalised with the origin bottom-left; pages are points with the origin top-left.
    private static func pageRect(_ box: CGRect, _ page: PageSize) -> CGRect {
        CGRect(x: box.minX * page.width, y: (1 - box.maxY) * page.height, width: box.width * page.width, height: box.height * page.height)
    }

    /// Synchronous version of `recognize(_:pageSize:)`. Blocks for up to about a second.
    /// Each word is Vision's best reading; its 2nd and 3rd readings of the line, where they differ, become the
    /// word's hidden `alternates` (searchable, never shown).
    static func recognizeNow(_ image: CGImage, pageSize: PageSize, request: Request = Request()) throws -> [IndexedWord] {
        let timing = Signposts.begin("search.ocr")
        var words: [IndexedWord] = []
        for observation in try request.perform(image) {
            let candidates = observation.topCandidates(3)
            guard let best = candidates.first else { continue }
            var line = lineWords(best, pageSize: pageSize)
            for other in candidates.dropFirst() where other.string.lowercased() != best.string.lowercased() {
                addAlternates(lineWords(other, pageSize: pageSize), to: &line)
            }
            words += line
        }
        timing?.end()
        return words
    }

    /// The words of one reading of a line, with boxes in page points.
    private static func lineWords(_ candidate: VNRecognizedText, pageSize: PageSize) -> [IndexedWord] {
        var words: [IndexedWord] = []
        let line = candidate.string
        line.enumerateSubstrings(in: line.startIndex..., options: .byWords) { word, range, _, _ in
            guard let word, let box = (try? candidate.boundingBox(for: range))?.boundingBox else { return }
            words.append(IndexedWord(text: word, rect: pageRect(box, pageSize)))
        }
        return words
    }

    /// Adds each word of another reading of the same line to the word of `line` it lines up with: the same
    /// position when both readings have as many words, else the word its box overlaps most horizontally. Words that
    /// read the same (ignoring case and accents) are skipped; a word keeps at most 4 alternates.
    static func addAlternates(_ other: [IndexedWord], to line: inout [IndexedWord]) {
        guard !line.isEmpty else { return }
        for (k, word) in other.enumerated() {
            func overlap(_ j: Int) -> CGFloat { min(line[j].rect.maxX, word.rect.maxX) - max(line[j].rect.minX, word.rect.minX) }
            let target = other.count == line.count ? k : line.indices.max { overlap($0) < overlap($1) }!
            guard other.count == line.count || overlap(target) > 0, line[target].alternates.count < 4 else { continue }
            let known = ([line[target].text] + line[target].alternates).map(SimilarWords.fold)
            guard !known.contains(SimilarWords.fold(word.text)) else { continue }
            line[target].alternates.append(word.text)
        }
    }
}
