import XCTest

@MainActor
final class TileLayoutUITests: XCTestCase {
    /// A replay of a crash report's last steps, 20 times: a tile thread's commit asks for a view's layout. Without
    /// `TileLayoutGuard` the app ends.
    func testLayoutOnATileThreadGoesToTheMainThread() {
        let app = launchApp(Seed.demo + ["-MarginTileLayoutTest", "YES"])
        let probe = app.otherElements["tileLayoutTest"]
        XCTAssertTrue(probe.appears(timeout: 15))
        XCTAssertTrue(wait("value BEGINSWITH 'done:'", probe, timeout: 90), "the app is still running")
        let value = probe.value as? String ?? ""
        add(XCTAttachment(string: value))
        XCTAssertFalse(value.contains("moved=0;"), "the tile thread was asked for a layout: \(value)")
        XCTAssertTrue(value.contains("laidOut=true"), "the layout was done on the main thread: \(value)")
    }

    /// Throwaway control: without the guard, expected to fail with the crash.
    func testControlWithoutGuard() {
        let app = launchApp(Seed.demo + ["-MarginTileLayoutTest", "YES", "-MarginTileGuardOff", "YES"])
        let probe = app.otherElements["tileLayoutTest"]
        XCTAssertTrue(wait("value BEGINSWITH 'done:'", probe, timeout: 60), "control: the app ended")
        XCTFail("control survived: \(probe.value as? String ?? "")")
    }
}
