import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// V3.5 phase 5a: the tool pop-up model (N2, T2a, T2b) — per-tool options, pen presets, the
/// highlighter-only eraser filter and the straight highlighter.
@Suite struct ToolOptionsTests {
    @Test func roundTripKeepsEveryField() throws {
        var options = ToolOptions(color: .inkBlue, width: 5, penStyle: .brush, fontSize: 21,
                                  presets: [PenPreset(penStyle: .ball, color: .inkRed, width: 2.5)],
                                  pressureSensitive: false, eraserMode: .partial,
                                  eraseHighlighterOnly: true, switchBackToPen: true,
                                  highlighterMode: .straight)
        options.addPreset()
        let data = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode(ToolOptions.self, from: data) == options)
    }

    @Test func optionsSavedBeforeSnapToTextStillLoad() throws {
        let options = ToolOptions(color: .highlighterYellow, width: 18)
        let data = try JSONEncoder().encode(options)
        #expect(!String(decoding: data, as: UTF8.self).contains("snapsToText"))
    }

    /// Straight used to be the default and was saved with every other choice, so it says nothing about what someone wants.
    @Test func highlighterIsFreehandAlsoWithOlderSettings() throws {
        let options = ToolOptions(color: .highlighterYellow, width: 18)
        #expect(options.highlighterMode == .freehand)
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Any])
        saved["highlighterMode"] = "straight"
        #expect(try JSONDecoder().decode(ToolOptions.self, from: JSONSerialization.data(withJSONObject: saved)) == options)
    }

    @Test func optionsSavedBeforeScribbleToEraseStillLoad() throws {
        let options = ToolOptions(color: .black, width: 2.5)
        let data = try JSONEncoder().encode(options)
        #expect(!String(decoding: data, as: UTF8.self).contains("scribbleErases"))
        #expect(try JSONDecoder().decode(ToolOptions.self, from: data) == options)
    }

    @Test func addPresetDeduplicatesAndCaps() {
        var options = ToolOptions(color: .black, width: 2.5)
        options.addPreset()
        options.addPreset()
        #expect(options.presets.count == 1)
        for i in 0..<20 {
            options.color = ColorRGBA(r: UInt8(i), g: 0, b: 0)
            options.addPreset()
        }
        #expect(options.presets.count == ToolOptions.presetLimit)
        // Re-adding an existing pen moves it to the end instead of duplicating it.
        let kept = options.presets[3]
        options.penStyle = kept.penStyle; options.color = kept.color; options.width = kept.width
        options.addPreset()
        #expect(options.presets.count == ToolOptions.presetLimit)
        #expect(options.presets.last?.color == kept.color)
    }

    @Test func applyPresetSwitchesTypeColourAndWidth() {
        var options = ToolOptions(color: .black, width: 2.5)
        let correction = PenPreset(penStyle: .ball, color: .inkRed, width: 1.5)
        options.apply(correction)
        #expect(options.penStyle == .ball)
        #expect(options.color == .inkRed)
        #expect(options.width == 1.5)
        options.removePreset(id: correction.id)
        options.presets = [correction]
        options.removePreset(id: correction.id)
        #expect(options.presets.isEmpty)
    }

    @Test func straightenedKeepsEndpointsAndAveragesPressure() {
        let points = [StrokePoint(x: 0, y: 10, pressure: 0.4, timeOffset: 0),
                      StrokePoint(x: 40, y: 24, pressure: 1, timeOffset: 0.2),
                      StrokePoint(x: 90, y: 6, pressure: 0.8, timeOffset: 0.5)]
        let straight = StrokeGeometry.straightened(points)
        #expect(straight.count == 2)
        #expect(straight[0] == points[0])
        #expect(straight[1].x == 90 && straight[1].y == 6)
        #expect(abs(straight[1].pressure - Float(2.2 / 3.0)) < 0.001)
        #expect(straight[1].timeOffset == 0.5)
        // Two points or fewer are already straight.
        #expect(StrokeGeometry.straightened(Array(points.prefix(2))) == Array(points.prefix(2)))
        // A straightened stroke still renders (no degenerate path).
        let stroke = Stroke(tool: .highlighter, color: .highlighterYellow, width: 18, points: straight)
        #expect(!StrokeGeometry.path(for: stroke).isEmpty)
    }

    @Test func eraserHighlighterOnlySkipsOtherStrokes() {
        let pen = Stroke(tool: .pen, color: .black, width: 2.5,
                         points: [StrokePoint(x: 0, y: 0), StrokePoint(x: 100, y: 0)])
        let highlight = Stroke(tool: .highlighter, color: .highlighterYellow, width: 18,
                               points: [StrokePoint(x: 0, y: 14), StrokePoint(x: 100, y: 14)])
        let elements: [CanvasElement] = [.stroke(pen), .stroke(highlight)]
        // A sweep halfway between the two lines is in reach of both (6 + 1.25 and 6 + 9).
        let sweep = (0...10).map { CGPoint(x: Double($0) * 10, y: 7) }
        let unfiltered = Set(PageEditing.strokeIDs(hitBy: sweep, radius: 6, in: elements))
        #expect(unfiltered == [pen.id, highlight.id])
        let session = PageEditing.EraserSession(elements: elements, radius: 6, pixelEraser: false, eraseHighlighterOnly: true)
        session.advance(with: sweep)
        #expect(session.commitResult().removedIDs == [highlight.id])
    }

    @Test func palettesMatchTheFigmaSets() {
        #expect(ColorRGBA.inkPalette.count == 14)
        #expect(Set(ColorRGBA.inkPalette).count == 14)
        #expect(ColorRGBA.inkPalette.first == ColorRGBA(r: 0x1A, g: 0x1A, b: 0x1A))
        #expect(ColorRGBA.inkPalette.last == .white)
        #expect(ColorRGBA.highlighterPalette.count == 6)
        #expect(ColorRGBA.highlighterPalette.allSatisfy { $0.a == 110 })
        #expect(ColorRGBA.highlighterPalette.first == ColorRGBA(r: 0xF5, g: 0xC5, b: 0x42, a: 110))
    }
}

@Test func colourNamesForCoversPalettesAndCustom() {
    #expect(ColorRGBA.covers.map(\.name) == ["Blue", "Rose", "Sage", "Lavender", "Tan"])
    #expect(ColorRGBA.penPalette.map(\.name) == ["Black", "Blue", "Red", "Green", "Gray"])
    #expect(ColorRGBA.highlighterPalette.map(\.name) == ["Yellow", "Green", "Pink", "Blue", "Purple", "Orange"])
    #expect(ColorRGBA.highlighterYellow.name == "Yellow")
    #expect(ColorRGBA.inkPalette[3].name == "Light Blue")
    #expect(ColorRGBA(r: 1, g: 2, b: 3).name == "Custom color")
}

@Test func inkThatNeedsAnEdge() {
    #expect(ColorRGBA.black.vanishes(onDark: true) && !ColorRGBA.black.vanishes(onDark: false))
    #expect(ColorRGBA.white.vanishes(onDark: false) && !ColorRGBA.white.vanishes(onDark: true))
    #expect(ColorRGBA.highlighterPalette.allSatisfy { !$0.vanishes(onDark: true) && !$0.vanishes(onDark: false) })
}

@Test func theLassoTellsWritingHighlightsTextAndImagesApart() {
    let ink = Stroke(tool: .pencil, color: .black, width: 2, points: []), mark = Stroke(tool: .highlighter, color: .highlighterYellow, width: 18, points: [])
    let elements: [CanvasElement] = [.stroke(ink), .stroke(mark), .text(TextElement(frame: .zero, text: "a")), .image(ImageElement(frame: .zero, assetID: "a"))]
    #expect(elements.map(LassoKind.init) == [.handwriting, .highlights, .text, .images])
    #expect(LassoKind.list([.images]) == "images")
    #expect(LassoKind.list([.images, .handwriting]) == "handwriting and images")
}

@Test func theStyleOfNewTextBoxesIsSavedAndOldSettingsStillOpen() throws {
    var options = ToolOptions(color: .black, width: 2)
    let old = try JSONEncoder().encode(options)
    #expect(try JSONDecoder().decode(ToolOptions.self, from: old).textStyle == nil)
    options.textStyle = TextRun(start: 0, length: 0, bold: true, font: "Georgia", align: .center)
    #expect(try JSONDecoder().decode(ToolOptions.self, from: JSONEncoder().encode(options)) == options)
}

@Test func aPageSizeTurnsAndKeepsItsDirection() {
    var size = PageSize.a4
    size.isLandscape = true
    #expect(size == PageSize(width: PageSize.a4.height, height: PageSize.a4.width))
    size.upright = .letter
    #expect(size == PageSize(width: 792, height: 612), "another size stays turned")
    size.isLandscape = false
    #expect(size == .letter)
}

/// A light touch with the brush is thinner, not a hairline.
@Test func theBrushNeverGetsThinnerThanAQuarterOfItsWidth() {
    let radii = [Float(0), 0.3, 1].map { StrokeGeometry.radius(tool: .pen, width: 10, pressure: $0, penStyle: .brush) }
    #expect(radii[0] >= 1.25 && radii[0] < radii[1] && radii[1] < radii[2] && radii[2] == 5)
}
