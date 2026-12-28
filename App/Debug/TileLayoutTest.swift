#if DEBUG && os(iOS)
import Synchronization
import UIKit

/// UI tests only (`-MarginTileLayoutTest`): replays the end of a rare crash report. A thread on a queue named like Core
/// Animation's tile queue commits while a view has changed constraints, so the commit asks for the view's layout there.
/// It doesn't show how a real tile thread gets to that point: 40 slow tiles in a real `CATiledLayer`, each finished
/// while a view waited for its layout, never did. See `TileLayoutGuard`.
@MainActor enum TileLayoutTest {
    private final class Probe: UIView {
        let box = UIView()
        lazy var boxWidth = box.widthAnchor.constraint(equalToConstant: 10)
        let label = UILabel()
        var extra: NSLayoutConstraint?
    }
    /// Draws one real tile, to see which queue Core Animation uses for it.
    private final class RealTile: NSObject, CALayerDelegate, Sendable {
        let seen = Mutex<(name: String, known: Bool)?>(nil)
        func draw(_ layer: CALayer, in context: CGContext) {
            let now = (name: String(cString: __dispatch_queue_get_label(nil)), known: TileLayoutGuard.isTileThread)
            seen.withLock { $0 = now }
        }
    }
    private static let realTile = RealTile()
    private static let worker = DispatchQueue(label: TileLayoutGuard.queue + ".test")

    /// The probe's value is "running", then "done: moved=<layouts sent to the main thread>; laidOut=<every change shows>;
    /// tileQueue=<the guard knows the queue a real tile is drawn on> <its name>".
    static func start(rounds: Int = 20) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { start(rounds: rounds) }
            return
        }
        let probe = Probe(frame: CGRect(x: 100, y: 100, width: 60, height: 20))
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = true
        probe.accessibilityIdentifier = "tileLayoutTest"
        probe.accessibilityValue = "running"
        probe.box.translatesAutoresizingMaskIntoConstraints = false
        probe.addSubview(probe.box)
        probe.label.translatesAutoresizingMaskIntoConstraints = false
        probe.label.isAccessibilityElement = false
        probe.addSubview(probe.label)
        NSLayoutConstraint.activate([
            probe.box.leadingAnchor.constraint(equalTo: probe.leadingAnchor), probe.box.topAnchor.constraint(equalTo: probe.topAnchor),
            probe.box.heightAnchor.constraint(equalToConstant: 10), probe.boxWidth,
            probe.label.leadingAnchor.constraint(equalTo: probe.box.trailingAnchor), probe.label.topAnchor.constraint(equalTo: probe.topAnchor)
        ])
        let tile = CATiledLayer()
        tile.frame = probe.bounds
        tile.delegate = realTile
        probe.layer.addSublayer(tile)
        window.addSubview(probe)
        tile.setNeedsDisplay()
        window.layoutIfNeeded()   // the layout engine belongs to the main thread from here on
        round(1, of: rounds, probe)
    }

    private static func round(_ number: Int, of rounds: Int, _ probe: Probe) {
        guard number <= rounds else { return finish(probe) }
        // All three leave work for the layout engine: a constraint, a view's own size, and a new constraint.
        probe.boxWidth.constant = CGFloat(10 + number)
        probe.label.text = String(repeating: "w", count: 1 + number % 7)
        probe.extra?.isActive = false
        probe.extra = probe.label.heightAnchor.constraint(greaterThanOrEqualToConstant: CGFloat(number))
        probe.extra?.isActive = true
        probe.label.setNeedsUpdateConstraints(); probe.setNeedsUpdateConstraints()
        nonisolated(unsafe) let layers = [probe.layer, probe.box.layer, probe.label.layer] + (probe.window.map { [$0.layer] } ?? [])
        let done = DispatchSemaphore(value: 0)
        worker.async {
            for layer in layers { layer.setNeedsLayout() }
            CATransaction.flush()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)   // the main thread is busy meanwhile
        poll({ probe.box.frame.width == probe.boxWidth.constant }) { laidOut in
            if !laidOut { missed += 1 }
            round(number + 1, of: rounds, probe)
        }
    }

    private static func finish(_ probe: Probe) {
        poll({ realTile.seen.withLock { $0 != nil } }) { _ in
            let tile = realTile.seen.withLock { $0 }
            probe.accessibilityValue = "done: moved=\(TileLayoutGuard.moved.load(ordering: .relaxed)); laidOut=\(missed == 0); tileQueue=\(tile?.known == true) \(tile?.name ?? "no tile drawn")"
        }
    }

    /// Rounds whose change never showed.
    private static var missed = 0

    /// Asks every 20 ms, for up to 2 s, whether something has happened. The first time after the main thread was free.
    private static func poll(_ happened: @escaping @MainActor () -> Bool, tries: Int = 100, then: @escaping @MainActor (Bool) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            if happened() { then(true) } else if tries > 0 { poll(happened, tries: tries - 1, then: then) } else { then(false) }
        }
    }
}
#endif
