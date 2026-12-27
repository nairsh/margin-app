import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

@Suite(.serialized)
@MainActor
struct InkPerfTests {
    @Test func spatialIndexHasZeroFalseNegatives() {
        var elements: [CanvasElement] = []
        for i in 0..<500 {
            let x = Float((i * 37) % 550), y = Float((i * 53) % 800)
            elements.append(.stroke(Stroke(tool: .pen, color: .black, width: 3, points: [
                StrokePoint(x: x, y: y), StrokePoint(x: x + 25, y: y + 18)
            ])))
        }
        // Oversized stroke spanning the whole page.
        elements.append(.stroke(Stroke(tool: .pen, color: .inkRed, width: 2, points: [
            StrokePoint(x: 0, y: 0), StrokePoint(x: 595, y: 842)
        ])))

        let grid = PageSpatialIndex(elements: elements)
        let queries = [
            CGRect(x: 0, y: 0, width: 100, height: 100),
            CGRect(x: 200, y: 300, width: 150, height: 150),
            CGRect(x: 450, y: 700, width: 200, height: 200),
        ]
        for q in queries {
            let indexed = Set(grid.candidateIndices(intersecting: q))
            for (i, e) in elements.enumerated() where e.bounds.intersects(q) {
                #expect(indexed.contains(i), "element \(i) missed by spatial index")
            }
        }
    }

    @Test func eraserSessionMatchesPixelEraseAndStrokeErase() {
        let s1 = Stroke(tool: .pen, color: .black, width: 4, points: (0..<40).map { i in
            StrokePoint(x: 40 + Float(i) * 5, y: 100, pressure: 0.7)
        })
        let s2 = Stroke(tool: .highlighter, color: .highlighterYellow, width: 14, points: (0..<30).map { i in
            StrokePoint(x: 40 + Float(i) * 5, y: 140, pressure: 1.0)
        })
        let s3 = Stroke(tool: .pen, color: .inkBlue, width: 3, points: (0..<20).map { i in
            StrokePoint(x: 300 + Float(i) * 4, y: 300, pressure: 0.5)
        })
        let elements: [CanvasElement] = [.stroke(s1), .stroke(s2), .stroke(s3)]
        let sweep: [CGPoint] = (0..<15).map { i in CGPoint(x: 110 + CGFloat(i) * 3, y: 80 + CGFloat(i) * 6) }

        // Pixel eraser incremental session vs reference pixelErase
        let session = PageEditing.EraserSession(elements: elements, radius: 10, pixelEraser: true)
        for i in sweep.indices {
            session.advance(with: [sweep[i]])
        }
        let commit = session.commitResult()
        let refHit = PageEditing.strokeIDs(hitBy: sweep, radius: 10, in: elements)
        #expect(commit.removedIDs == refHit)

        let refPieces: [Stroke] = [s1, s2, s3]
            .filter { refHit.contains($0.id) }
            .flatMap { PageEditing.pixelErase(stroke: $0, eraserPoints: sweep, radius: 10) }
        let sessionPieces: [Stroke] = commit.replacementPieces.compactMap {
            if case .stroke(let s) = $0 { return s }; return nil
        }
        #expect(sessionPieces.count == refPieces.count)
        for (a, b) in zip(sessionPieces, refPieces) {
            #expect(a.points == b.points)
            #expect(a.tool == b.tool && a.color == b.color && a.width == b.width)
        }

        // The whole sweep in one call cuts in the same places as sample by sample.
        let atOnce = PageEditing.EraserSession(elements: elements, radius: 10, pixelEraser: true)
        atOnce.advance(with: sweep)
        #expect(atOnce.commitResult().removedIDs == commit.removedIDs)
        #expect(EraserSessionTests.same(atOnce.previewElements(), session.previewElements(), page: Set(elements.map(\.id))))

        // Highlighter-only stroke eraser
        let hlSession = PageEditing.EraserSession(elements: elements, radius: 10, pixelEraser: false, eraseHighlighterOnly: true)
        hlSession.advance(with: sweep)
        #expect(hlSession.commitResult().removedIDs == [s2.id])
    }

    @Test func hugeCoordinatesAndHugeStraightStrokeAreSafe() {
        // Huge stroke coordinates (x = 1e30) must never trap Int(floor(...)) in PageSpatialIndex or EraserSession.
        let hugeStroke = Stroke(tool: .pen, color: .black, width: 3, points: [
            StrokePoint(x: 1e30, y: 1e30), StrokePoint(x: 1e30 + 10, y: 1e30 + 10)
        ])
        let normalStroke = Stroke(tool: .pen, color: .black, width: 3, points: [
            StrokePoint(x: 20, y: 20), StrokePoint(x: 60, y: 20)
        ])
        let grid = PageSpatialIndex(elements: [.stroke(hugeStroke), .stroke(normalStroke)])
        let cands = grid.candidateIndices(intersecting: CGRect(x: 15, y: 15, width: 50, height: 10))
        #expect(cands.contains(1))
        let session = PageEditing.EraserSession(elements: [.stroke(hugeStroke), .stroke(normalStroke)], radius: 8, pixelEraser: false)
        session.advance(with: [CGPoint(x: 30, y: 10), CGPoint(x: 30, y: 30)])
        #expect(session.commitResult().removedIDs == [normalStroke.id])

        // A damaged stroke that starts on the page: drawing it and erasing part of it must not trap either.
        let runaway = Stroke(tool: .pen, color: .black, width: 3, points: [
            StrokePoint(x: 20, y: 20), StrokePoint(x: 60, y: 20), StrokePoint(x: 1e30, y: 20)
        ])
        #expect(!StrokeGeometry.path(for: runaway).isEmpty)
        #expect(!StrokeGeometry.smoothedPoints(runaway.points).isEmpty)
        let cut = PageEditing.EraserSession(elements: [.stroke(runaway)], radius: 8, pixelEraser: true)
        cut.advance(with: [CGPoint(x: 40, y: 10), CGPoint(x: 40, y: 30)])
        #expect(cut.commitResult().removedIDs == [runaway.id])

        // 20,000-point straight stroke must decimate in linear O(n) time (never quadratic hang).
        let straightPts: [StrokePoint] = (0..<20_000).map { i in
            StrokePoint(x: Float(i) * 0.5, y: 100, pressure: 0.7)
        }
        let straight = Stroke(tool: .pen, color: .black, width: 2, points: straightPts)
        let clock = ContinuousClock()
        var pathEmpty = true
        let elapsed = clock.measure {
            let p = StrokeGeometry.path(for: straight)
            pathEmpty = p.isEmpty
        }
        #expect(!pathEmpty)
        #expect(elapsed < .seconds(2))
    }
}
