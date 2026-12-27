import CoreGraphics
import Foundation

/// Pull past the last page and hold to add one (THE-131): the decision, without the view. The page is added when the finger
/// lets go, so scrolling back up first cancels it. A fling only bounces: no finger holds it there.
public struct PullToAddPage: Equatable, Sendable {
    public enum Stage: Equatable, Sendable { case none, pulling, holding, ready }

    /// How far past the end, in points as the scroll view shows them (it gives way about half as far as the finger moves).
    public static let distance: CGFloat = 64
    /// Seconds to hold it there.
    public static let hold: TimeInterval = 0.4
    /// A pull shorter than this shows nothing.
    private static let start: CGFloat = 16

    public private(set) var stage = Stage.none
    private var heldSince: TimeInterval?

    public init() {}

    /// `past`: how far the end of the last page is scrolled past its resting place. `time`: seconds on any steady clock.
    public mutating func moved(past: CGFloat, at time: TimeInterval) {
        // Once there, a finger that relaxes a little is still holding.
        let needed = heldSince == nil ? Self.distance : Self.distance * 0.75
        guard past >= needed else {
            heldSince = nil
            stage = past >= Self.start ? .pulling : .none
            return
        }
        let since = heldSince ?? time
        heldSince = since
        stage = time - since >= Self.hold ? .ready : .holding
    }

    /// The finger is up, or the pull was taken over (a pinch): whether to add a page. Only the first call can say yes.
    public mutating func ended() -> Bool {
        defer { self = PullToAddPage() }
        return stage == .ready
    }
}
