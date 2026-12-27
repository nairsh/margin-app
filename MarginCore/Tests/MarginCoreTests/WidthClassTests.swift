import Testing
@testable import MarginCore

@Test func widthClassesFollowTheDesignBreakpoints() {
    // Figma reference widths: 660 pt windowed iPad (B1/B2), 760 pt narrow Mac (3.5-M6), 900 pt narrow Mac (B12),
    // 1024 pt iPad portrait-ish, 1194 pt iPad Pro 11" landscape, 1376 pt iPad Pro 13" landscape.
    #expect(WidthClass(width: 320) == .compact)
    #expect(WidthClass(width: 660) == .compact)
    #expect(WidthClass(width: 760) == .compact)
    #expect(WidthClass(width: 899.5) == .compact)
    #expect(WidthClass(width: 900) == .regular)
    #expect(WidthClass(width: 1024) == .regular)
    #expect(WidthClass(width: 1194) == .regular)
    #expect(WidthClass(width: 1200) == .regular)
    #expect(WidthClass(width: 1200.5) == .expanded)
    #expect(WidthClass(width: 1376) == .expanded)
}

@Test func widthClassesAreOrdered() {
    #expect(WidthClass.compact < .regular)
    #expect(WidthClass.regular < .expanded)
    #expect(WidthClass.allCases.sorted() == [.compact, .regular, .expanded])
}
