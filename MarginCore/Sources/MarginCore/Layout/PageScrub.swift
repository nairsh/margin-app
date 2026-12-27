import CoreGraphics

/// The handle at the right edge of a long document (UX-110): where it sits in its track, and which page it is on.
public struct PageScrub: Sendable, Equatable {
    /// Shorter documents don't need it.
    public static let fewestPages = 20

    public var pageCount: Int
    /// How far the handle can move: the track's height less its own.
    public var travel: CGFloat

    public init(pageCount: Int, travel: CGFloat) {
        self.pageCount = pageCount
        self.travel = travel
    }

    /// 0 at the top of the track, 1 at its end.
    public func progress(handleTop y: CGFloat) -> CGFloat { travel > 0 ? min(1, max(0, y / travel)) : 0 }

    /// The page (from 0) for a place in the track: the first at its top, the last at its end.
    public func page(at progress: CGFloat) -> Int {
        guard pageCount > 1, progress.isFinite else { return 0 }
        return Int((min(1, max(0, progress)) * CGFloat(pageCount - 1)).rounded())
    }
}
