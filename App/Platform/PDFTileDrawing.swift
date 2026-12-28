import Foundation
import MarginCore
import QuartzCore
import Synchronization
#if os(iOS)
import UIKit
#endif

/// The PDF tiles drawn last, for every page on screen together: with a cache per page, a fast scroll through a long PDF
/// held one for each page it had passed. Gone with the last canvas.
final class PDFTileCache: NSObject, Sendable {
    @MainActor private static weak var current: PDFTileCache?
    @MainActor static var shared: PDFTileCache {
        if let current { return current }
        let new = PDFTileCache()
        current = new
        return new
    }
    /// NSCache is safe to use from any thread; it just isn't marked so.
    nonisolated(unsafe) private let images = NSCache<NSString, CGImage>()

    private override init() {
        super.init()
        images.totalCostLimit = 24 * 1024 * 1024
        #if os(iOS)
        NotificationCenter.default.addObserver(self, selector: #selector(purge), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #endif
    }
    @objc private func purge() { images.removeAllObjects() }

    /// The PDF file is named after its content, so a tile never goes out of date.
    static func key(_ ref: PDFPageRef, _ rect: CGRect, _ scale: CGFloat) -> NSString {
        "\(ref.assetID)-\(ref.pageIndex)-\(ref.rotation)-\(rect)-\(scale)" as NSString
    }
    func image(_ key: NSString) -> CGImage? { images.object(forKey: key) }
    func keep(_ image: CGImage, _ key: NSString) { images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
}

/// CATiledLayer requests only the exposed 512-pixel regions, on its worker pool.
final class PDFTileDrawing: NSObject, CALayerDelegate, Sendable {
    private static let workers = DispatchSemaphore(value: 3)
    private struct State {
        var snapshot: (PDFPageRef, URL, PDFPageRenderer)?
        var generation = 0
        var opening: Signposts.Interval?
    }
    private let state = Mutex(State())
    private let cache: PDFTileCache

    init(cache: PDFTileCache) {
        self.cache = cache
        super.init()
    }

    func set(ref: PDFPageRef?, url: URL?, renderer: PDFPageRenderer) {
        state.withLock {
            $0.generation += 1
            $0.snapshot = ref.flatMap { ref in url.map { (ref, $0, renderer) } }
        }
    }

    /// Ends with the first tile drawn, or is cancelled when the PDF can't be read; after that both do nothing.
    func setOpening(_ interval: Signposts.Interval) {
        state.withLock { $0.opening = interval }
    }

    func clear() {
        state.withLock { $0.generation += 1; $0.snapshot = nil }
    }

    func draw(_ layer: CALayer, in context: CGContext) {
        Self.workers.wait()
        defer { Self.workers.signal() }
        let now = state.withLock { $0 }
        guard let (ref, url, renderer) = now.snapshot else { return }
        let rect = context.boundingBoxOfClipPath
        let scale = hypot(context.ctm.a, context.ctm.c)
        let key = PDFTileCache.key(ref, rect, scale)
        let image: CGImage
        if let cached = cache.image(key) { image = cached }
        else {
            guard let rendered = try? renderer.renderTile(ref, assetURL: url, rect: rect, scale: scale) else {
                now.opening?.cancel()
                return
            }
            image = rendered
            cache.keep(image, key)
        }
        guard state.withLock({ $0.generation == now.generation }) else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
        now.opening?.end()
    }
}
