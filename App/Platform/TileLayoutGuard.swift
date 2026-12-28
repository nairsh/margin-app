#if os(iOS)
import os
import Synchronization
import UIKit

/// Keeps UIKit layout off the threads that draw the page's tiles.
///
/// When a `CATiledLayer` worker has drawn a tile, Core Animation shows it with a commit on that worker's thread. Rarely,
/// that commit also lays out a view. With Auto Layout changes pending that ends the app ("Modifications to the layout
/// engine must not be performed from a background thread"). It is known from a crash report of ours and one other app's
/// (https://developer.apple.com/forums/thread/820296); what makes the commit reach a view isn't known, and our drawing
/// touches no views.
///
/// This stops the crash at that step; it doesn't remove what leads to it. On those threads a view's layout is skipped,
/// and asked for again on the main thread. Layout on the main thread, or on any other thread, is as before. If an iOS
/// version names its queue differently, this does nothing; TileLayoutUITests checks the name on the iOS it runs on.
enum TileLayoutGuard {
    /// The start of the name of Core Animation's queue, from the crash report.
    static let queue = "com.apple.coreanimation.imageprovider"
    /// How many layouts went to the main thread instead (for the test).
    static let moved = Atomic<Int>(0)

    /// Whether this is one of Core Animation's tile threads.
    static var isTileThread: Bool { !Thread.isMainThread && String(cString: __dispatch_queue_get_label(nil)).hasPrefix(queue) }

    /// Once, at launch.
    static func install() {
        let selector = #selector(UIView.layoutSublayers(of:))
        guard let method = class_getInstanceMethod(UIView.self, selector) else { return }
        typealias Layout = @convention(c) (UIView, Selector, CALayer) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Layout.self)
        let guarded: @convention(block) (UIView, CALayer) -> Void = { view, layer in
            if isTileThread {
                if moved.add(1, ordering: .relaxed).oldValue == 0 {
                    // Once per launch: the first sign of how often this happens to people.
                    Logger(subsystem: "com.nairsh.margin", category: "tiles").fault("A tile thread was asked to lay out \(String(describing: type(of: view)), privacy: .public); moved to the main thread")
                }
                DispatchQueue.main.async { view.setNeedsLayout() }
            } else {
                original(view, selector, layer)
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(guarded))
    }
}
#endif
