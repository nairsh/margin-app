import Foundation
import Testing
@testable import MarginCore

@Suite struct AccessibilityLabelTests {
    @Test func valueParts() {
        #expect(AccessibilityLabelRule.value(["Current page", nil, "Bookmarked"]) == "Current page, Bookmarked")
        #expect(AccessibilityLabelRule.value([nil, "  ", ""]) == "")
        #expect(AccessibilityLabelRule.value([]) == "")
        #expect(AccessibilityLabelRule.value([" Selected ", "Current page"]) == "Selected, Current page")
    }

    @Test func counts() {
        #expect(AccessibilityLabelRule.count(0, singular: "match", plural: "matches") == "0 matches")
        #expect(AccessibilityLabelRule.count(1, singular: "match", plural: "matches") == "1 match")
        #expect(AccessibilityLabelRule.count(4, singular: "match", plural: "matches") == "4 matches")
    }

    @Test func cleanedCollapsesWhitespace() {
        #expect(AccessibilityLabelRule.cleaned("  Page\n  3 ") == "Page 3")
        #expect(AccessibilityLabelRule.cleaned("\u{00A0}\t") == "")
    }

    @Test func catalogTitlesAreCleanLabels() {
        for spec in CommandCatalog.standard.specs {
            #expect(!spec.title.isEmpty, "\(spec.id)")
            #expect(AccessibilityLabelRule.cleaned(spec.title) == spec.title, "\(spec.id): \(spec.title)")
            if let active = spec.activeTitle { #expect(AccessibilityLabelRule.cleaned(active) == active, "\(spec.id)") }
        }
    }
}

@Test func aPageIsSpokenAsWhatItHoldsThenItsWords() {
    let page = UUID()
    #expect(PageContent(pageID: page).spokenDescription(words: "", pdf: false) == "Empty page")
    let ink = CanvasElement.stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 0, y: 0)]))
    let text = CanvasElement.text(TextElement(frame: .zero, text: "Typed", fontSize: 17, color: .black))
    let image = CanvasElement.image(ImageElement(frame: .zero, assetID: "a"))
    #expect(PageContent(pageID: page, elements: [ink, text]).spokenDescription(words: "from the PDF", pdf: true)
        == "PDF page, Handwriting, 1 text box. Typed from the PDF")
    #expect(PageContent(pageID: page, elements: [image, image]).spokenDescription(words: "", pdf: false) == "2 images")
}
