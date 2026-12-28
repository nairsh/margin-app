import Foundation
import Testing
@testable import MarginCore

private let splitLeft = UUID(uuidString: "00000000-0000-4000-8000-000000000301")!
private let splitRight = UUID(uuidString: "00000000-0000-4000-8000-000000000302")!

@Test func splitLayoutPairsTwoDocumentsWithTheRightSideActiveByDefault() {
    let layout = SplitLayout(leftID: splitLeft, rightID: splitRight)
    #expect(layout.activeSide == .right)
    #expect(layout.activeID == splitRight)
    #expect(layout.id(for: .left) == splitLeft)
    #expect(layout.side(for: splitLeft) == .left)
    #expect(layout.side(for: splitRight) == .right)
    #expect(layout.contains(splitLeft) && layout.contains(splitRight))
    #expect(layout.dividerFraction == 0.5)
}

@Test func splitLayoutActivationSwapAndClose() {
    var layout = SplitLayout(leftID: splitLeft, rightID: splitRight, activeSide: .left,
                             dividerFraction: 0.4)
    layout.activate(.right)
    #expect(layout.activeID == splitRight)

    layout.swap()
    // The same document stays active, on the other side; the divider mirrors.
    #expect(layout.leftID == splitRight && layout.rightID == splitLeft)
    #expect(layout.activeID == splitRight && layout.activeSide == .left)
    #expect(layout.dividerFraction == 0.6)

    #expect(layout.closing(.left) == splitLeft)
    #expect(layout.closing(.right) == splitRight)
}

@Test func splitDividerClampsToTheMinimumPaneWidths() {
    var layout = SplitLayout(leftID: splitLeft, rightID: splitRight)
    // 1000 pt wide: each pane keeps at least 320 pt, so the fraction stays within 0.32...0.68.
    layout.setDividerFraction(0.05, totalWidth: 1000)
    #expect(layout.dividerFraction == 0.32)
    layout.setDividerFraction(0.95, totalWidth: 1000)
    #expect(abs(layout.dividerFraction - 0.68) < 0.000_001)
    layout.setDivider(x: 250, totalWidth: 1000)
    #expect(layout.dividerFraction == 0.32)
    layout.setDivider(x: 500, totalWidth: 1000)
    #expect(layout.dividerFraction == 0.5)
    // A stored fraction is also clamped for the width it is drawn at.
    layout.setDividerFraction(0.9, totalWidth: .infinity)
    #expect(abs(layout.fraction(forTotalWidth: 1000) - 0.68) < 0.000_001)
    #expect(abs(layout.fraction(forTotalWidth: 2000) - 0.84) < 0.000_001)
}

@Test func splitDividerOnANarrowWidthSplitsEvenly() {
    var layout = SplitLayout(leftID: splitLeft, rightID: splitRight)
    layout.setDividerFraction(0.9, totalWidth: 500)
    #expect(layout.dividerFraction == 0.5)
    #expect(SplitLayout.clampFraction(.nan, totalWidth: 1000) == 0.5)
    #expect(SplitLayout.clampFraction(-1, totalWidth: 1000) == 0.32)
}

@Test func splitKeepsBothTabsAndRoutesReopenedDocuments() throws {
    var layout = SplitLayout(leftID: splitLeft, rightID: splitRight, leftHasPDF: true, rightHasPDF: false)
    #expect(layout.activeID == splitLeft)
    #expect(layout.includingBothPanes(in: [splitLeft]) == [splitLeft, splitRight])
    #expect(layout.includingBothPanes(in: [splitRight, splitLeft]) == [splitRight, splitLeft])
    let side = try #require(layout.side(for: splitRight))
    layout.activate(side)
    #expect(layout.activeID == splitRight)
    #expect(layout.id(for: layout.activeSide.other) == splitLeft)
}

@Test func dividingEvenlyPutsTheDividerInTheMiddle() {
    var split = SplitLayout(leftID: UUID(), rightID: UUID())
    split.setDivider(x: 700, totalWidth: 1000)
    #expect(split.fraction(forTotalWidth: 1000) > 0.6)
    split.divideEvenly()
    #expect(split.fraction(forTotalWidth: 1000) == 0.5)
}
