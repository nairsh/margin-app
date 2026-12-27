/// Increase Contrast stroke widths (Figma V3.5 handoff, "Accessibility requirements"; R1a Light·IC, R2 Dark·IC and
/// N12 Light·IC). Pure values, so the design system and screens share one table and `swift test` covers it.

/// Stroke and ring widths for the system Contrast setting. Increase Contrast strengthens separators, rings and the
/// active-pane edge (handoff: selected tool 1.5 → 2 pt, active pane edge 2 → 3 pt; N12 Light·IC shows the 3 pt edge,
/// and border tokens also carry stronger Light·IC / Dark·IC colours).
public struct StrokeMetrics: Sendable, Equatable {
    public let increasedContrast: Bool
    /// 1 pt borders, separators and the solid glass edge; 1.5 pt with Increase Contrast.
    public let hairline: Double
    /// Keyboard focus ring: 2 pt; 3 pt with Increase Contrast.
    public let focusRing: Double
    /// Selected-tool ring: 1.5 pt; 2 pt with Increase Contrast.
    public let toolRing: Double
    /// Split-view active-pane edge (N12): 2 pt; 3 pt with Increase Contrast.
    public let paneEdge: Double
    /// Card or row selection ring: 2 pt; 3 pt with Increase Contrast.
    public let selectionRing: Double

    public init(increasedContrast: Bool) {
        self.increasedContrast = increasedContrast
        hairline = increasedContrast ? 1.5 : 1
        focusRing = increasedContrast ? 3 : 2
        toolRing = increasedContrast ? 2 : 1.5
        paneEdge = increasedContrast ? 3 : 2
        selectionRing = increasedContrast ? 3 : 2
    }

    public static let standard = StrokeMetrics(increasedContrast: false)
    public static let increased = StrokeMetrics(increasedContrast: true)
}
