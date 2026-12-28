import XCTest

// Recording runs (`scripts/capture.sh`): a video, lossless screenshots and a timed step list per test, reviewed
// afterwards. Classes built on `CaptureCase` are skipped in every normal test run.

/// Each test becomes `<captures>/<Class>-<test>/`: `video.mp4`, `steps.tsv` (seconds into the video, name, frame) and
/// `<nn> <name>.png`. The recording and the list are kept when the test fails or crashes.
@MainActor
class CaptureCase: XCTestCase {
    private var folder: URL?
    private var started = 0.0
    private var count = 0
    private var log: FileHandle?

    override func setUp() async throws {
        // xcodebuild passes TEST_RUNNER_MARGIN_CAPTURE on as MARGIN_CAPTURE.
        guard let root = ProcessInfo.processInfo.environment["MARGIN_CAPTURE"] else { throw XCTSkip("scripts/capture.sh runs these") }
        XCUIDevice.shared.orientation = .portrait
        let name = self.name.replacingOccurrences(of: "[-\\[\\]]", with: "", options: .regularExpression).replacingOccurrences(of: " ", with: "-")
        let folder = URL(filePath: root).appending(path: name)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        try host("contrast disabled")   // in case the test before this one ended with it on
        try host("record \(name)")
        let steps = folder.appending(path: "steps.tsv")
        try "seconds\tstep\tframe\n".write(to: steps, atomically: true, encoding: .utf8)
        log = try FileHandle(forWritingTo: steps)
        try log?.seekToEnd()
        started = Double(try String(contentsOf: folder.appending(path: "started"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    override func tearDown() async throws {
        guard folder != nil else { return }
        mark("end")
        try host("stop")
    }

    /// Asks scripts/capture.sh, which runs beside the test, to do something on the Mac; it deletes the request when done.
    /// `record <name>`, `stop`, `contrast enabled|disabled`.
    func host(_ request: String) throws {
        let ask = folder!.deletingLastPathComponent().appending(path: "ask")
        try "\(request)\n".write(to: ask, atomically: true, encoding: .utf8)
        let end = Date() + 180   // the end of a long video takes a while to write
        while FileManager.default.fileExists(atPath: ask.path) {
            guard Date() < end else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "capture.sh didn't answer: \(request)"]) }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /// Logs what comes next, with the time in the video and the element's frame. Takes no screenshot, so it can't
    /// disturb an animation or the page's tiles.
    func mark(_ name: String, _ element: XCUIElement? = nil) {
        // Read the frame first: it can take a tenth of a second.
        let frame = element.flatMap { $0.exists ? $0.frame : nil }.map { String(format: "%.1f,%.1f,%.1f,%.1f", $0.minX, $0.minY, $0.width, $0.height) } ?? ""
        // Written at once, so a crash keeps what was logged.
        log?.write(Data((String(format: "%.3f", Date().timeIntervalSince1970 - started) + "\t\(name)\t\(frame)\n").utf8))
    }

    /// `mark`, then a lossless screenshot. Use it when the screen is still.
    func step(_ name: String, _ element: XCUIElement? = nil) {
        mark(name, element)
        guard let folder else { return }
        count += 1
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appending(path: String(format: "%02d ", count) + name + ".png"))
    }

    /// Saves text beside the screenshots.
    func note(_ name: String, _ text: String) {
        if let folder { try? text.write(to: folder.appending(path: name + ".txt"), atomically: true, encoding: .utf8) }
    }

    func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date() + seconds) }
}

/// Real multi-finger paths. XCTest's public API only drags in a straight line and pinches about an element's centre at
/// one speed; its own event classes (private, in the test bundle only) take any path.
@MainActor
enum Fingers {
    typealias Path = [(at: TimeInterval, to: CGPoint)]

    /// The simulator moves the finger from point to point in real time, like XCTest's own drags (which send only the two
    /// ends). Points closer than about a frame were delivered all at once: a 2 s stroke took 0.4 s. So a path is thinned
    /// to one point per 0.05 s, and paths of under 0.4 s, which have to be quick anyway, keep all of theirs.
    private static func paced(_ path: Path) -> Path {
        guard let last = path.last, last.at >= 0.4 else { return path }
        var kept = Array(path.prefix(1))
        for sample in path.dropFirst() where sample.at - kept[kept.count - 1].at >= 0.049 { kept.append(sample) }
        if kept[kept.count - 1].at < last.at { kept.append(last) }
        return kept
    }

    static func play(_ paths: [Path], paced isPaced: Bool = true) {
        typealias InitTouch = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> Unmanaged<AnyObject>
        typealias Synthesize = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
        func make(_ name: String) -> AnyObject { (NSClassFromString(name)! as AnyObject).perform(NSSelectorFromString("alloc"))!.takeUnretainedValue() }
        func function<F>(_ object: AnyObject, _ name: String, _: F.Type) -> (F, Selector) {
            let selector = NSSelectorFromString(name)
            return (unsafeBitCast(object.method(for: selector), to: F.self), selector)
        }
        let blank = make("XCSynthesizedEventRecord")
        let (initRecord, recordSelector) = function(blank, "initWithName:interfaceOrientation:", InitRecord.self)
        let record = initRecord(blank, recordSelector, "fingers", (XCUIDevice.shared.orientation == .landscapeLeft ? UIInterfaceOrientation.landscapeRight : .portrait).rawValue).takeUnretainedValue()
        for path in (isPaced ? paths.map(paced) : paths) {
            guard let first = path.first, let last = path.last else { continue }
            let raw = make("XCPointerEventPath")
            let (initTouch, touchSelector) = function(raw, "initForTouchAtPoint:offset:", InitTouch.self)
            let touch = initTouch(raw, touchSelector, first.to, first.at).takeUnretainedValue()
            let (move, moveSelector) = function(touch, "moveToPoint:atOffset:", Move.self)
            for sample in path.dropFirst() { move(touch, moveSelector, sample.to, sample.at) }
            let (lift, liftSelector) = function(touch, "liftUpAtOffset:", Lift.self)
            lift(touch, liftSelector, last.at + 0.01)
            _ = record.perform(NSSelectorFromString("addPointerEventPath:"), with: touch)
        }
        let (synthesize, synthesizeSelector) = function(record, "synthesizeWithError:", Synthesize.self)
        var error: NSError?
        XCTAssertTrue(synthesize(record, synthesizeSelector, &error), "\(error?.localizedDescription ?? "")")
    }

    /// Two fingers on a 45° line around `centre`, `from` to `to` points apart, eased like a hand; the middle moves by
    /// `drift`. They rest 0.2 s before they lift, so what's drawn at the end is the gesture's result, not its speed.
    static func pinch(at centre: CGPoint, from: CGFloat, to: CGFloat, seconds: TimeInterval, drift: CGVector = .zero) {
        let steps = max(6, Int(seconds * 60))
        func finger(_ side: CGFloat) -> Path {
            var path: Path = (0...steps).map { i in
                let t = CGFloat(i) / CGFloat(steps), eased = t * t * (3 - 2 * t)
                let half = from * pow(to / from, eased) / 2 * 0.7071 * side
                return (seconds * Double(t), CGPoint(x: centre.x + drift.dx * eased + half, y: centre.y + drift.dy * eased + half))
            }
            path.append((seconds + 0.2, path.last!.to))
            return path
        }
        play([finger(-1), finger(1)])
    }

    /// Joined-up loops like handwriting, 120 samples a second.
    static func write(from start: CGPoint, width: CGFloat, height: CGFloat, loops: Int, seconds: TimeInterval) {
        let count = max(8, Int(seconds * 120))
        play([(0...count).map { i in
            let t = Double(i) / Double(count), a = t * Double(loops) * 2 * .pi
            return (seconds * t, CGPoint(x: start.x + width * t + height * 0.35 * sin(a), y: start.y - height / 2 * (1 - cos(a))))
        }])
    }
}
