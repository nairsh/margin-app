import CoreGraphics

/// The handle at the right edge of a long document (UX-110): where it sits in its track. Its place is
/// the share of the scroll length, as the system's bar has it, so pages of different heights don't make it jump; which page is
/// there says the layout (`PageStackGeometry.page(atProgress:)`).
public struct PageScrub: Sendable, Equatable {
    /// Shorter documents don't need it.
    public static let fewestPages = 20

    /// How far the handle can move: the track's height less its own.
    public var travel: CGFloat

    public init(travel: CGFloat) {
        self.travel = travel
    }

    /// 0 at the top of the track, 1 at its end.
    public func progress(handleTop y: CGFloat) -> CGFloat { travel > 0 ? min(1, max(0, y / travel)) : 0 }
}
