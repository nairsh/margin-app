import CoreGraphics
import Testing
@testable import MarginCore

@Suite struct TileCoverTests {
    private let page = CGRect(x: 0, y: 0, width: 612, height: 792)

    @Test func aBoxInOneTileIsCompleteAtOnce() {
        var cover = TileCover(CGRect(x: 10, y: 10, width: 50, height: 20), on: page)
        #expect(!cover.isBegun && !cover.isComplete)
        cover.add(CGRect(x: 0, y: 0, width: 128, height: 128))
        #expect(cover.isComplete)
    }

    @Test func aBoxAcrossTilesWaitsForTheLast() {
        var cover = TileCover(CGRect(x: 100, y: 10, width: 100, height: 20), on: page)
        cover.add(CGRect(x: 0, y: 0, width: 128, height: 128))
        #expect(cover.isBegun && !cover.isComplete)
        cover.add(CGRect(x: 0, y: 0, width: 128, height: 128))
        #expect(!cover.isComplete, "the same tile again")
        cover.add(CGRect(x: 128, y: 0, width: 128, height: 128))
        #expect(cover.isComplete)
    }

    @Test func otherTilesDoNotCount() {
        var cover = TileCover(CGRect(x: 10, y: 10, width: 50, height: 20), on: page)
        cover.add(CGRect(x: 512, y: 0, width: 512, height: 512))
        #expect(!cover.isBegun)
    }

    @Test func inkPastThePageIsNotWaitedFor() {
        var cover = TileCover(CGRect(x: -20, y: 10, width: 60, height: 20), on: page)
        cover.add(CGRect(x: 0, y: 0, width: 128, height: 128))
        #expect(cover.isComplete)
    }
}
