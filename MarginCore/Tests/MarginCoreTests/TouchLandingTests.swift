import Testing
@testable import MarginCore

/// Which touch draws when a hand rests beside the Pencil (THE-92).
struct TouchLandingTests {
    @Test func aPalmNeverStopsThePencil() {
        for fingers in 0...3 {
            #expect(TouchLanding(pencilDrawing: true, pencilLanded: false, fingers: fingers) == .ignore)
        }
    }

    @Test func aPencilWinsOverFingersThatLandedFirstOrWithIt() {
        for fingers in 0...3 {
            #expect(TouchLanding(pencilDrawing: false, pencilLanded: true, fingers: fingers) == .draw)
        }
    }

    @Test func oneFingerDrawsAndMoreAreAGesture() {
        #expect(TouchLanding(pencilDrawing: false, pencilLanded: false, fingers: 1) == .draw)
        #expect(TouchLanding(pencilDrawing: false, pencilLanded: false, fingers: 2) == .cancel)
        #expect(TouchLanding(pencilDrawing: false, pencilLanded: false, fingers: 3) == .cancel)
    }

    @Test func fingersThatDoNotDrawChangeNothing() {
        #expect(TouchLanding(pencilDrawing: false, pencilLanded: false, fingers: 0) == .ignore)
    }
}
