/// Widths of the iPad's document tabs (Figma R1, B9): 200 pt while they fit; then all shrink together to 180; then the
/// inactive ones on to 132 while the active tab keeps 180; after that the row scrolls.
public struct TabRowLayout: Equatable, Sendable {
    public let active: Double
    public let inactive: Double
    public let overflows: Bool

    /// `room`: the row without its paddings, other buttons and paired split tab. `hasActive`: false in split view, where
    /// the paired tab is the active one. `gap`: between tabs.
    public init(count: Int, room: Double, hasActive: Bool = true, gap: Double = 4) {
        let free = room - gap * Double(count), share = free / Double(max(1, count))
        if count == 0 || share >= 180 || !hasActive {
            active = max(132, min(280, share)); inactive = active; overflows = count > 0 && share < 132
        } else {
            let rest = (free - 180) / Double(max(1, count - 1))
            active = 180; inactive = max(132, rest); overflows = rest < 132
        }
    }
}
