#if DEBUG && os(iOS)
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
    private static let worker = DispatchQueue(label: TileLayoutGuard.queue + ".test")

    /// The probe's value is "running", then "done: moved=<layouts sent to the main thread>; laidOut=<the last change shows>".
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
        window.addSubview(probe)
        window.layoutIfNeeded()   // the layout engine belongs to the main thread from here on
        round(1, of: rounds, probe)
    }

    private static func round(_ number: Int, of rounds: Int, _ probe: Probe) {
        guard number <= rounds else {
            let laidOut = probe.box.frame.width == probe.boxWidth.constant
            probe.accessibilityValue = "done: moved=\(TileLayoutGuard.moved.load(ordering: .relaxed)); laidOut=\(laidOut)"
            return
        }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { round(number + 1, of: rounds, probe) }
    }
}
#endif
