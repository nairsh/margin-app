import Testing
@testable import MarginCore

// P7a: the Increase Contrast stroke table (R1a Light·IC, R2 Dark·IC, N12 Light·IC).

@Test func strokeMetricsGrowWithIncreaseContrast() {
    let standard = StrokeMetrics.standard
    let ic = StrokeMetrics.increased
    #expect(!standard.increasedContrast)
    #expect(ic.increasedContrast)

    // Hairline borders and separators: 1 → 1.5 pt. Focus ring: 2 → 3 pt.
    #expect(standard.hairline == 1)
    #expect(ic.hairline == 1.5)
    #expect(standard.focusRing == 2)
    #expect(ic.focusRing == 3)
    // Selected tool: 1.5 → 2 pt (handoff). Active pane edge: 2 → 3 pt (N12 Light·IC).
    #expect(standard.toolRing == 1.5)
    #expect(ic.toolRing == 2)
    #expect(standard.paneEdge == 2)
    #expect(ic.paneEdge == 3)
    // Selection rings get stronger too: 2 → 3 pt.
    #expect(standard.selectionRing == 2)
    #expect(ic.selectionRing == 3)

    let constructed = StrokeMetrics(increasedContrast: true)
    #expect(constructed == ic)
    #expect(StrokeMetrics(increasedContrast: false) == standard)
    #expect(StrokeMetrics(increasedContrast: true).focusRing > StrokeMetrics(increasedContrast: false).focusRing)
}
