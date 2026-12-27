import CoreGraphics
import Testing
@testable import MarginCore

@Suite struct TileCoverTests {
    @Test func aBoxInOneTileIsCompleteAtOnce() {
        var cover = TileCover(CGRect(x: 10, y: 10, width: 50, height: 20))
        #expect(!cover.isBegun && !cover.isComplete)
        cover.add(CGRect(x: 0, y: 0, width: 128, height: 128))
        #expect(cover.isComplete)
    }

    @Test func aBoxAcrossTilesWaitsForTheLast() {
        var cover = TileCover(CGRect(x: 100, y: 10, width: 100, height: 20))
        cover.add(CGRect(x: 0, y: 0, width: 128, height: 128))
        #expect(cover.isBegun && !cover.isComplete)
        cover.add(CGRect(x: 0, y: 0, width: 128, height: 128))
        #expect(!cover.isComplete, "the same tile again")
        cover.add(CGRect(x: 128, y: 0, width: 128, height: 128))
        #expect(cover.isComplete)
    }

    @Test func otherTilesDoNotCount() {
        var cover = TileCover(CGRect(x: 10, y: 10, width: 50, height: 20))
        cover.add(CGRect(x: 512, y: 0, width: 512, height: 512))
        #expect(!cover.isBegun)
    }
}
