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
    private var inFlight: [String: Task<RenderedThumbnail, Error>] = [:]
    private let pdf = PDFPageRenderer(capacity: 2)

    func removeAll() {
        entries.removeAll(keepingCapacity: false)
        totalBytes = 0
        pdf.removeAll()
    }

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
        if let running = inFlight[key] { return try await running.value }
        let task = Task.detached(priority: .utility) { try render() }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let value = try await task.value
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

struct NotebookTile: View {
    let summary: NotebookSummary
    let session: AppSession
    let listMode: Bool
    @State private var image: CGImage?
    @State private var thumbnailFailed = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var large: Bool { typeSize.isAccessibilitySize }
    var body: some View {
        HStack(spacing: large ? 12 : 16) {
            if listMode {
                cover.frame(width: large ? 88 : 58, height: large ? 118 : 78)
                details
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 12) { cover.frame(height: 205); details }
                Spacer(minLength: 0)
            }
        }
        .task(id: summary.modifiedAt) {
            do {
                let value = try await ThumbnailCache.shared.image(rootURL: session.library.rootURL, notebook: summary)
                if !Task.isCancelled { image = value.image; thumbnailFailed = false }
            } catch { if !Task.isCancelled { thumbnailFailed = true } }
        }
    }
    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7).fill(summary.coverColor.swiftUIColor)
            if let image {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                }.padding(.leading, 7)
            }
            // Dark text in both appearances: covers are always pastel.
            if thumbnailFailed { Label("Preview unavailable", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.black.opacity(0.7)).padding() }
        }.overlay(alignment: .leading) { Rectangle().fill(.black.opacity(0.12)).frame(width: 7) }
            .clipShape(RoundedRectangle(cornerRadius: 7)).shadow(color: .black.opacity(0.14), radius: 4, y: 3)
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator, lineWidth: 0.5))   // the edge in dark mode
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(summary.title).mText(.headline).foregroundStyle(DS.token.textPrimary)
                    .lineLimit(large ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                if summary.isFavorite {
                    Image(systemName: "star.fill").foregroundStyle(DS.workspace.star).font(.caption)
                        .accessibilityLabel("Favorite")
                }
            }
            if large {
                // AX3/AX5 (B4/B4b): the metadata wraps under the title instead of sharing one line with the badges.
                VStack(alignment: .leading, spacing: 4) {
                    modifiedDate
                    statusBadges
                }
            } else {
                HStack {
                    modifiedDate
                    Spacer()
                    statusBadges
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var modifiedDate: some View {
        Text(summary.modifiedAt, style: .date).mText(.caption).foregroundStyle(DS.token.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var statusBadges: some View {
        HStack(spacing: 8) { DocumentBadges(summary: summary, session: session) }.font(.caption)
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
