import XCTest

/// On-demand app benchmarks (`scripts/bench.sh`). Skipped unless the runner gets MARGIN_BENCH=1,
/// which xcodebuild passes on from `TEST_RUNNER_MARGIN_BENCH=1`.
@MainActor
final class BenchmarkUITests: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MARGIN_BENCH"] == "1", "set TEST_RUNNER_MARGIN_BENCH=1 to run benchmarks")
    }

    /// Launch to first frame, with an empty test library (so the number doesn't depend on what's on the simulator).
    func testColdLaunch() {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) {
            let app = XCUIApplication()
            app.launchArguments = ["-MarginUITestReset", "YES"]
            app.launch()
            app.terminate()
        }
    }

    /// Import and open a generated 500-page PDF; the app times import + open itself and shows it in a notice.
    func testFiveHundredPagePDFOpen() {
        let app = launchApp(Seed.demoNoPages + ["-MarginTestPDFPages", "500", "-MarginForcePencilOnly", "YES"], canvasTimeout: nil)
        importTestPDF(app)
        let notice = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Import + open'")).firstMatch
        XCTAssertTrue(notice.appears(timeout: 30))
        print("[app-bench] 500-page PDF \(notice.label)")
        XCTAssertTrue(app.staticTexts["benchmarkMemory"].appears(timeout: 10))
        print("[app-bench] 500-page PDF open \(app.staticTexts["benchmarkMemory"].label)")
    }
}
