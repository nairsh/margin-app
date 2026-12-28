import Foundation

/// One side of a split view (Figma N12 `136:40723`, M5 `129:2970`): two documents side by side, one of them active.
/// The active side is where document, page, selection and canvas commands act.
public enum SplitSide: String, Sendable, CaseIterable {
    case left, right

    public var other: SplitSide { self == .left ? .right : .left }
}

/// The pairing of two open documents in split view, with the divider position between them.
///
/// Pure value logic, tested without any UI: which document is on which side, which side is active, and where
/// the divider may sit so that neither pane is squeezed below a usable width.
public struct SplitLayout: Equatable, Sendable {
    public private(set) var leftID: UUID
    public private(set) var rightID: UUID
    public private(set) var activeSide: SplitSide
    /// Fraction of the total width given to the left pane, before clamping to the current width.
    private(set) var dividerFraction: Double

    /// The narrowest a pane may become, in points, however the divider is dragged.
    static let minimumPaneWidth: Double = 320
    static let defaultDividerFraction = 0.5

    public init(leftID: UUID, rightID: UUID, activeSide: SplitSide = .right,
                dividerFraction: Double = 0.5) {
        precondition(leftID != rightID, "A split view pairs two different documents")
        self.leftID = leftID
        self.rightID = rightID
        self.activeSide = activeSide
        self.dividerFraction = Self.clampFraction(dividerFraction, totalWidth: .infinity)
    }

    /// A lone PDF takes focus. Otherwise the right pane starts active.
    public init(leftID: UUID, rightID: UUID, leftHasPDF: Bool, rightHasPDF: Bool) {
        self.init(leftID: leftID, rightID: rightID, activeSide: leftHasPDF && !rightHasPDF ? .left : .right)
    }

    func includingBothPanes(in tabs: [UUID]) -> [UUID] {
        tabs + [leftID, rightID].filter { !tabs.contains($0) }
    }

    public func id(for side: SplitSide) -> UUID { side == .left ? leftID : rightID }

    public func side(for id: UUID) -> SplitSide? {
        if id == leftID { return .left }
        if id == rightID { return .right }
        return nil
    }

    public func contains(_ id: UUID) -> Bool { side(for: id) != nil }

    /// The document commands act on: the active pane's document.
    public var activeID: UUID { id(for: activeSide) }

    public mutating func activate(_ side: SplitSide) { activeSide = side }

    /// Swaps the sides. The same document stays active, now on the other side.
    public mutating func swap() {
        Swift.swap(&leftID, &rightID)
        activeSide = activeSide.other
        dividerFraction = 1 - dividerFraction
    }

    /// Closing one side leaves the other as the single document. Returns the remaining document id.
    public func closing(_ side: SplitSide) -> UUID { id(for: side.other) }

    /// Moves the divider to `fraction`, clamped so neither pane drops below `minimumPaneWidth` at `totalWidth`.
    public mutating func setDividerFraction(_ fraction: Double, totalWidth: Double) {
        dividerFraction = Self.clampFraction(fraction, totalWidth: totalWidth)
    }

    /// Both sides equally wide.
    public mutating func divideEvenly() { dividerFraction = Self.defaultDividerFraction }

    /// Moves the divider so the left pane ends at `x` points, clamped to the minimum pane widths.
    public mutating func setDivider(x: Double, totalWidth: Double) {
        guard totalWidth > 0 else { return }
        setDividerFraction(x / totalWidth, totalWidth: totalWidth)
    }

    /// The fraction clamped so both panes keep at least `minimumPaneWidth` where the total width allows it.
    /// A total width under twice the minimum cannot satisfy both: the panes split the space evenly instead.
    static func clampFraction(_ fraction: Double, totalWidth: Double) -> Double {
        let value = fraction.isFinite ? min(max(fraction, 0), 1) : defaultDividerFraction
        guard totalWidth.isFinite, totalWidth > 0 else { return value }
        // Too narrow for two minimum panes: split evenly rather than squeezing one side away.
        guard totalWidth >= 2 * minimumPaneWidth else { return defaultDividerFraction }
        let lower = minimumPaneWidth / totalWidth
        return min(max(value, lower), 1 - lower)
    }

    /// The divider fraction to draw at a concrete total width: the stored value, clamped for that width.
    public func fraction(forTotalWidth totalWidth: Double) -> Double {
        Self.clampFraction(dividerFraction, totalWidth: totalWidth)
    }
}
