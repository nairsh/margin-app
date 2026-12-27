import CoreGraphics

/// Where a floating menu (the lasso EditMenu) goes next to a selection, in view points. Pure geometry, so the
/// edge cases are unit-tested: above the selection with a gap when it fits, else below, else pinned to the top of
/// the visible area (over the selection: a near-full-page selection must not push its menu off the clipped page).
/// Horizontally it is centred on the selection and clamped inside the visible area at any zoom.
public enum MenuPlacement {
    public enum Edge: Equatable, Sendable { case above, below, inside }

    /// The menu's top-left corner and which side it went to. `visible` is the part of the canvas the user can
    /// see, in the same space as `selection`; `inset` keeps the menu off its edges.
    public static func place(menu size: CGSize, selection: CGRect, visible: CGRect, gap: CGFloat = 8,
                             inset: CGFloat = 4) -> (origin: CGPoint, edge: Edge) {
        let area = visible.insetBy(dx: inset, dy: inset)
        let x = clamp(selection.midX - size.width / 2, area.minX, area.maxX - size.width)
        let aboveY = selection.minY - gap - size.height
        if aboveY >= area.minY, aboveY + size.height <= area.maxY { return (CGPoint(x: x, y: aboveY), .above) }
        let belowY = selection.maxY + gap
        if belowY >= area.minY, belowY + size.height <= area.maxY { return (CGPoint(x: x, y: belowY), .below) }
        // No room either side: inside the visible area, as close to the selection's top as it can be.
        let y = clamp(max(selection.minY, area.minY) + gap, area.minY, area.maxY - size.height)
        return (CGPoint(x: x, y: y), .inside)
    }

    /// `value` kept between `low` and `high`; `low` wins when the range is empty (a menu wider than the view
    /// stays left-aligned, so its first commands remain visible).
    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        max(low, min(value, high))
    }
}
