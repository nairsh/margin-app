import Foundation
import MarginCore
import QuartzCore
import Synchronization
#if os(iOS)
import UIKit
#endif

/// CATiledLayer requests only the exposed 512-pixel regions, on its worker pool.
/// Each canvas owns its cache; destroying an offscreen canvas releases its tiles.
final class PDFTileDrawing: NSObject, CALayerDelegate, Sendable {
    private static let workers = DispatchSemaphore(value: 3)
    private struct State {
        var snapshot: (PDFPageRef, URL, PDFPageRenderer)?
        var generation = 0
        var opening: Signposts.Interval?
    }
    private let state = Mutex(State())
    /// NSCache is safe to use from any thread; it just isn't marked so.
    nonisolated(unsafe) private let cache = NSCache<NSString, CGImage>()

    override init() {
        super.init()
        cache.totalCostLimit = 24 * 1024 * 1024
        #if os(iOS)
        NotificationCenter.default.addObserver(self, selector: #selector(purge), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #endif
    }

    @objc private func purge() { cache.removeAllObjects() }

    func set(ref: PDFPageRef?, url: URL?, renderer: PDFPageRenderer) {
        state.withLock {
            $0.generation += 1
            $0.snapshot = ref.flatMap { ref in url.map { (ref, $0, renderer) } }
            cache.removeAllObjects()
        }
    }

    /// Ends with the first tile drawn, or is cancelled when the PDF can't be read; after that both do nothing.
    func setOpening(_ interval: Signposts.Interval) {
        state.withLock { $0.opening = interval }
    }

    func clear() {
        state.withLock { $0.generation += 1; $0.snapshot = nil; cache.removeAllObjects() }
    }

    func draw(_ layer: CALayer, in context: CGContext) {
        Self.workers.wait()
        defer { Self.workers.signal() }
        let now = state.withLock { $0 }
        guard let (ref, url, renderer) = now.snapshot else { return }
        let rect = context.boundingBoxOfClipPath
        let scale = hypot(context.ctm.a, context.ctm.c)
        let key = "\(rect)-\(scale)" as NSString
        let image: CGImage
        if let cached = cache.object(forKey: key) { image = cached }
        else {
            guard let rendered = try? renderer.renderTile(ref, assetURL: url, rect: rect, scale: scale) else {
                now.opening?.cancel()
                return
            }
            image = rendered
            guard state.withLock({
                guard $0.generation == now.generation else { return false }
                cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
                return true
            }) else { return }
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
