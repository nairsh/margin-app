import Foundation

/// How far the pages must scroll so the line being typed isn't under the keyboard.
public enum CaretReveal {
    /// Room kept between the line and the keyboard.
    public static let margin: CGFloat = 32

    /// The change of the scroll offset; 0 when the line is in view. All values run down the same axis, in points on screen.
    /// - Parameters:
    ///   - caret: the line with the cursor, top to bottom.
    ///   - visible: what can be seen of the pages, from their top to the keyboard.
    ///   - offset: the scroll offset now.
    ///   - range: the offsets the pages can rest at.
    public static func scroll(caret: ClosedRange<CGFloat>, visible: ClosedRange<CGFloat>, offset: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        // A line taller than the room left shows its bottom, where the text goes on.
        let margin = min(margin, max(0, (visible.upperBound - visible.lowerBound - (caret.upperBound - caret.lowerBound)) / 2))
        let below = caret.upperBound + margin - visible.upperBound, above = visible.lowerBound + margin - caret.lowerBound
        let wanted: CGFloat = below > 0 ? below : above > 0 ? -above : 0
        guard wanted != 0 else { return 0 }
        let goal = min(max(offset + wanted, range.lowerBound), range.upperBound)
        // Already past an end (a bounce): never the other way than the line needs.
        return wanted > 0 ? max(0, goal - offset) : min(0, goal - offset)
    }
}
