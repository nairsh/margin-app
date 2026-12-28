@testable import MarginCore
import Testing

@Test func tabsShrinkBeforeTheRowScrolls() {
    #expect(TabRowLayout(count: 2, room: 1060).active == 280 && TabRowLayout(count: 5, room: 1060).active == 208, "up to 280 pt each while they fit")
    let six = TabRowLayout(count: 5, room: 960)
    #expect(six.active == 188 && six.inactive == 188 && !six.overflows)
    let seven = TabRowLayout(count: 7, room: 1060)
    #expect(seven.active == 180 && abs(seven.inactive - 142) < 0.01 && !seven.overflows)
    let twelve = TabRowLayout(count: 12, room: 1060)
    #expect(twelve.active == 180 && twelve.inactive == 132 && twelve.overflows)
    let split = TabRowLayout(count: 3, room: 411, hasActive: false)
    #expect(split.inactive == 133 && !split.overflows, "beside a split pair no tab needs the active one's 180 pt")
    #expect(TabRowLayout(count: 3, room: 400, hasActive: false).overflows)
    #expect(!TabRowLayout(count: 1, room: 1060).overflows && !TabRowLayout(count: 0, room: 0).overflows)
}
