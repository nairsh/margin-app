import MarginCloud
import MarginCore
import SwiftUI

// CGImage is immutable. Only the background renderer creates it; the UI reads it.
struct RenderedThumbnail: @unchecked Sendable {
    let image: CGImage?
    /// The page's own size, to place marks on its picture.
    var pageSize = CGSize.zero
}

actor ThumbnailCache {
    static let shared = ThumbnailCache()
    /// The longer side of a small thumbnail: rows, the page browser, templates.
    static let smallPixels = 256
    private struct Entry {
        let value: RenderedThumbnail
        let bytes: Int
        var stamp: UInt64
    }
    /// 64 MB: about 55 card pictures, or three screens of cards. A memory warning empties the cache.
    private let byteBudget = 64 * 1024 * 1024
    private var entries: [String: Entry] = [:]
    private var totalBytes = 0
    private var accessCounter: UInt64 = 0
    private let renders = SharedTasks<String, RenderedThumbnail>()
    private let pdf = PDFPageRenderer(capacity: 2)

    func removeAll() {
        entries.removeAll(keepingCapacity: false)
        totalBytes = 0
        pdf.removeAll()
    }

    /// The pictures stay. An open PDF keeps every font and photo it has decoded.
    func closePDFs() { pdf.removeAll() }

    private func cached(_ key: String) -> RenderedThumbnail? {
        guard var entry = entries[key] else { return nil }
        accessCounter &+= 1
        entry.stamp = accessCounter
        entries[key] = entry
        return entry.value
    }

    private func store(_ value: RenderedThumbnail, for key: String) {
        let bytes = value.image.map { $0.bytesPerRow * $0.height } ?? 0
        if let old = entries[key] { totalBytes -= old.bytes }
        accessCounter &+= 1
        entries[key] = Entry(value: value, bytes: bytes, stamp: accessCounter)
        totalBytes += bytes
        evictIfNeeded()
    }

    private func evictIfNeeded() {
        guard totalBytes > byteBudget, entries.count > 1 else { return }
        let sorted = entries.sorted { $0.value.stamp < $1.value.stamp }
        for (k, v) in sorted {
            guard totalBytes > byteBudget, entries.count > 1 else { break }
            entries.removeValue(forKey: k)
            totalBytes -= v.bytes
        }
    }

    /// A page as it was last saved; the first one without a `pageID`.
    func image(rootURL: URL, notebook: NotebookSummary, pageID: UUID? = nil, pixels: Int = smallPixels) async throws -> RenderedThumbnail {
        let notebookID = notebook.id
        let pdf = self.pdf
        return try await image(key: "\(notebookID)-\(pageID?.uuidString ?? "")-\(notebook.modifiedAt.timeIntervalSinceReferenceDate)-\(pixels)") {
            guard let (page, content) = try LibraryStore.pageSnapshot(pageID, rootURL: rootURL, notebookID: notebookID) else {
                return RenderedThumbnail(image: nil)
            }
            try Task.checkCancellation()   // scrolled past
            let assets = LibraryStore.assetsURL(rootURL: rootURL, notebookID: notebookID)
            return Self.renderThumbnail(page: page, content: content,
                                        pdfURL: page.pdfBacking.map { assets.appending(path: $0.assetID) },
                                        assetsURL: assets, pdf: pdf, pixels: pixels)
        }
    }

    /// A page of the open notebook (the page browser) or of a template.
    func image(page: PageInfo, content: PageContent, pdfURL: URL?, assetsURL: URL? = nil, key: String) async -> RenderedThumbnail {
        let pdf = self.pdf
        let value = try? await image(key: key) {
            Self.renderThumbnail(page: page, content: content, pdfURL: pdfURL, assetsURL: assetsURL, pdf: pdf, pixels: Self.smallPixels)
        }
        return value ?? RenderedThumbnail(image: nil)
    }

    /// The cached image, the render already running for `key`, or a new one.
    private func image(key: String, render: @escaping @Sendable () throws -> RenderedThumbnail) async throws -> RenderedThumbnail {
        if let hit = cached(key) { return hit }
        let value = try await renders.value(for: key, render)
        store(value, for: key)
        return value
    }

    private nonisolated static func renderThumbnail(page: PageInfo, content: PageContent, pdfURL: URL?, assetsURL: URL?, pdf: PDFPageRenderer, pixels: Int) -> RenderedThumbnail {
        let timing = Signposts.begin("thumbnail.render")
        defer { timing?.end() }
        var content = content
        let file = page.pdfBacking.flatMap { ref in pdfURL.flatMap { try? pdf.document(ref.assetID, at: $0) } }
        if file == nil, let ref = page.pdfBacking {
            // A grey page where the PDF can't be read.
            content.elements.insert(.image(ImageElement(frame: CGRect(x: 0, y: 0, width: page.size.width, height: page.size.height), assetID: ref.assetID)), at: 0)
        }
        var images: [String: CGImage] = [:]
        for element in content.elements {
            if case .image(let image) = element, images[image.assetID] == nil, let assetsURL,
               let data = try? Data(contentsOf: assetsURL.appending(path: image.assetID)),
               let decoded = ImageImport.decode(data, maxPixels: pixels) { images[image.assetID] = decoded }
        }
        return RenderedThumbnail(image: PageRenderer.thumbnail(page: page, content: content, maxPixelSize: pixels,
            image: { images[$0] }, pdf: { _ in file }), pageSize: CGSize(width: page.size.width, height: page.size.height))
    }
}

/// What a tile or card says about its notebook beside the date: cards due, and what sync needs attention for. The tile
/// is a button, so these are a label and an image, not nested buttons.
struct DocumentBadges: View {
    let summary: NotebookSummary
    let session: AppSession

    var body: some View {
        let due = session.shared.dueCounts[summary.id] ?? 0
        if due > 0 {
            Label("\(due)", systemImage: "rectangle.on.rectangle.angled").labelStyle(.titleAndIcon).foregroundStyle(DS.token.accentBlue)
                .accessibilityElement().accessibilityLabel(MDocCard.dueText(due)).accessibilityIdentifier("tileDue_\(summary.title)")
        }
        // Only uploading or a problem; the library toolbar shows off, offline and synced.
        let status = session.shared.syncStatus(notebook: summary.id)
        if status == .syncing || status.isError {
            Image(systemName: status.symbol).foregroundStyle(status.isError ? DS.token.accentRed : DS.token.textSecondary)
                .accessibilityLabel(status.message).accessibilityIdentifier("tileSync_\(summary.title)")
        }
    }
}
