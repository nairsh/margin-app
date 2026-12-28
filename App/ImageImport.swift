import Foundation
import ImageIO
import MarginCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Decode a bounded, orientation-correct preview; the original bytes remain the saved asset.
enum ImageImport {
    static func decode(_ data: Data, maxPixels: Int = 1600) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    @MainActor static var clipboardChangeCount: Int {
        #if os(iOS)
        UIPasteboard.general.changeCount
        #else
        NSPasteboard.general.changeCount
        #endif
    }

    @MainActor static var clipboardData: Data? {
        #if os(iOS)
        UIPasteboard.general.image?.pngData()
        #else
        guard let image = NSImage(pasteboard: .general), let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
        #endif
    }
}

/// Decoded photos shared by every page view, by asset file. Only a shortcut for coming back to a page: a page on
/// screen holds its own photos (`PageDisplay`), so one with more photos than fit here doesn't decode them again.
actor ImageAssetCache {
    static let shared = ImageAssetCache()
    /// NSCache is thread-safe, so `cached` can answer without waiting for a decode.
    nonisolated(unsafe) private let images: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        #if os(iOS)
        cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB on iOS/iPadOS
        #else
        cache.totalCostLimit = 128 * 1024 * 1024 // 128 MB on macOS
        #endif
        return cache
    }()

    func removeAll() { images.removeAllObjects() }

    nonisolated func cached(_ url: URL) -> RenderedThumbnail? {
        images.object(forKey: url as NSURL).map { RenderedThumbnail(image: $0) }
    }

    /// Decodes off the main thread, one photo at a time. nil when the file is missing or can't be read.
    func load(_ url: URL) -> RenderedThumbnail? {
        if let ready = cached(url) { return ready }   // another pane, or a page load that was cancelled, decoded it
        let timing = Signposts.begin("image.decode")
        guard let data = try? Data(contentsOf: url), let image = ImageImport.decode(data) else { return nil }
        timing?.end()
        store(image, for: url)
        return RenderedThumbnail(image: image)
    }

    nonisolated func store(_ image: CGImage, for url: URL) {
        images.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
    }
}

extension EditorState {
    /// `session`: the window it was started in. It shows what happened if this editor is off screen when it ends.
    func insertImage(_ data: Data, on pageID: UUID, at middle: CGPoint? = nil, in session: AppSession) async {
        defer { session.showError(of: self) }
        let decoded = await Task.detached(priority: .userInitiated) { RenderedThumbnail(image: ImageImport.decode(data)) }.value
        guard let image = decoded.image else { errorMessage = "This file could not be read as an image."; return }
        // Hashed and written off the main thread too; dropped again if one of the checks below stops here.
        let staged: StagedAsset
        do { staged = try await document.stageAsset(data, kind: .image) } catch {
            if !dropsImport(in: session) { errorMessage = error.localizedDescription }
            return
        }
        guard !dropsImport(in: session), commitText() else { return }
        guard let page = self.page(pageID) else {
            errorMessage = "The image wasn’t added, because its page was deleted meanwhile."
            return
        }
        let scale = min(page.size.width / 2 / CGFloat(image.width), page.size.height / 2 / CGFloat(image.height), 1)
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        // In the middle of the page, or where the page's menu was opened, all of it on the page.
        let middle = middle ?? CGPoint(x: page.size.width / 2, y: page.size.height / 2)
        let origin = CGPoint(x: min(max(0, middle.x - size.width / 2), page.size.width - size.width), y: min(max(0, middle.y - size.height / 2), page.size.height - size.height))
        let leftPage = isOnScreen && !visiblePages.contains(pageID)
        let inserted = change {
            let asset = try document.addAsset(staged)
            // Already decoded above: cached before the edit, the page shows it at once instead of a grey box.
            ImageAssetCache.shared.store(image, for: document.assetURL(asset.id))
            let element = CanvasElement.image(ImageElement(frame: CGRect(origin: origin, size: size), assetID: asset.id))
            try document.apply(.add([element]), to: pageID)
            // A large photo takes a moment. Someone who writes or has gone to another page by now is left alone: no jump
            // away from there, and no lasso in the hand that holds the pen.
            guard !isDrawing, !leftPage else { return }
            place(element, on: pageID)
            scrollRequest = pageID
        }
        if inserted, leftPage { notice = EditorNotice(text: "The image was added to page \(pageNumber(of: pageID)).") }
        // A picker can finish after its editor closes. Keep this state alive until
        // the imported element is saved, rather than relying on a weak autosave task.
        if inserted { _ = await saveNow() }
    }
    func pasteImage(on pageID: UUID, at middle: CGPoint? = nil, in session: AppSession) {
        if let data = ImageImport.clipboardData { Task { await insertImage(data, on: pageID, at: middle, in: session) } }
        else { notice = EditorNotice(text: "Copy an image in Photos or another app, then choose Paste Image.") }
    }
    func pasteFromClipboard(into pageID: UUID, in session: AppSession) {
        if !clipboard.isEmpty, clipboardChangeCount == ImageImport.clipboardChangeCount {
            paste(into: pageID)
        } else if let data = ImageImport.clipboardData {
            Task { await insertImage(data, on: pageID, in: session) }
        } else { paste(into: pageID) }
    }
}
