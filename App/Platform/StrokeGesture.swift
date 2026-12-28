import MarginCore
import SwiftUI

/// The tool and its settings that a gesture on the canvas uses. Taken when it starts, so the live preview and the
/// saved result always agree.
struct StrokeInput {
    var tool = EditorTool.pen
    var options = EditorTool.pen.defaultOptions
    var drawnShape = DrawnShape.rectangle
    /// "Draw and hold" snapping is always on (the shape tool), not only after a hold.
    var shapeTool = false
    var laserLine = false
    var rectangularLasso = false
    var lassoKinds = Set(LassoKind.allCases)
}

/// What a finished gesture hands to the editor.
struct FinishedStroke {
    let input: StrokeInput
    let points: [StrokePoint]
    let startedAt: Date
    let snap: Bool
    let shape: RecognizedShape?
    /// The eraser's work so far, so the save needs no second hit test.
    let erased: PageEditing.EraserSession?
}

/// One gesture on the canvas, from touch or mouse down until it is saved or dropped: the live drawing, and "draw and
/// hold", which turns ink into a clean shape that then follows the pointer. `TouchCanvas` and `MouseCanvas` feed it.
@MainActor
final class StrokeGesture {
    let drawing = CanvasLayers()
    /// The canvas the gesture started on; nil when there is none.
    private(set) var canvas: PlatformCanvas?
    private var startTime: TimeInterval = 0
    private var startedAt = Date()
    private var holdTask: Task<Void, Never>?
    private var holdPoint = CGPoint.zero
    private var holdSince: TimeInterval = 0
    private var snapped: RecognizedShape?
    /// Where the pen was when the hold snapped; `stretched` counts from there.
    private var snapPoint = CGPoint.zero
    private var stretched: RecognizedShape?
    /// What the held shape took instead of the ink. It goes back if there was no hold.
    private var heldSamples: [StrokePoint] = []
    private var startPoint = CGPoint.zero
    /// The farthest the pointer got from where it landed, in page points.
    private(set) var travel: CGFloat = 0

    var isActive: Bool { canvas != nil }
    /// A held stroke became a clean shape; the canvas lets it be felt.
    var snappedAt: ((CGPoint) -> Void)?

    /// `time` is the event's own timestamp (seconds since boot), here and below.
    func begin(on canvas: PlatformCanvas, at point: CGPoint, time: TimeInterval) {
        self.canvas = canvas
        canvas.activity(true)
        startTime = time
        startedAt = Date().addingTimeInterval(time - ProcessInfo.processInfo.systemUptime)
        snapped = nil; stretched = nil
        #if DEBUG
        stalled = false
        #endif
        holdPoint = point; holdSince = time
        startPoint = point; travel = 0
        drawing.begin(canvas.input, textHighlight: canvas.textHighlight)
        armHold()
    }

    /// Seconds since the gesture began, for its samples.
    func offset(of time: TimeInterval) -> Float { Float(max(0, time - startTime)) }

    func add(_ samples: [StrokePoint], predicted: [StrokePoint] = []) {
        guard canvas?.input.tool != .text else { return }
        drawing.append(samples, predictions: predicted)
    }

    /// The pointer moved, through `samples`. False when a held shape took the move, so it isn't ink.
    func move(to point: CGPoint, time: TimeInterval, samples: [StrokePoint]) -> Bool {
        #if DEBUG
        if TestHooks.current.stallsMidStroke, !stalled, time - startTime > 0.75 { stalled = true; Thread.sleep(forTimeInterval: 1) }
        #endif
        travel = max(travel, hypot(point.x - startPoint.x, point.y - startPoint.y))
        let dropped = dropFalseHold(samples)
        if let snapped {
            heldSamples += samples
            stretched = ShapeRecognizer.stretch(snapped, from: snapPoint, to: point)
            _ = drawing.previewShape(as: stretched)
            return false
        }
        if dropped || hypot(point.x - holdPoint.x, point.y - holdPoint.y) > 4 {
            // Moving only pushes the deadline back; the one hold task stays.
            holdPoint = point; holdSince = time
            if holdTask == nil { armHold() }
        }
        return true
    }

    /// The pointer lifted. The caller saves the result, then calls `end()`. Nil for a text tap, which has no ink.
    func finish(at point: CGPoint, time: TimeInterval, lastSamples: () -> [StrokePoint]) -> FinishedStroke? {
        guard let canvas else { return nil }
        holdTask?.cancel()
        guard canvas.input.tool != .text else {
            canvas.tapText(point)
            drawing.cancel()
            return nil
        }
        let samples = lastSamples()
        _ = dropFalseHold(samples, liftedAt: time)
        if let snapped {
            stretched = ShapeRecognizer.stretch(snapped, from: snapPoint, to: Self.testContinuation(from: snapPoint) ?? point)
        } else {
            drawing.append(samples)
        }
        let (points, erased) = drawing.finish()
        return FinishedStroke(input: canvas.input, points: points, startedAt: startedAt,
                              snap: snapped != nil || canvas.input.shapeTool, shape: stretched ?? snapped, erased: erased)
    }

    func end() {
        holdTask?.cancel()
        let ended = canvas
        canvas = nil
        ended?.activity(false)
    }

    /// Drops the gesture and its live drawing.
    func cancel() {
        end()
        drawing.cancel()
    }

    /// While the app is busy, touches wait, and a moving pen looks like one that rests. Their own times tell: when it moved
    /// on or lifted before the 0.6 s were over, there was no hold, and the stroke stays the ink it was.
    private func dropFalseHold(_ samples: [StrokePoint], liftedAt lift: TimeInterval = .infinity) -> Bool {
        guard snapped != nil else { return false }
        let end = holdSince + 0.6
        guard lift < end || samples.contains(where: { $0.timeOffset < offset(of: end) && hypot(CGFloat($0.x) - holdPoint.x, CGFloat($0.y) - holdPoint.y) > 4 })
        else { return false }
        snapped = nil; stretched = nil
        drawing.append(heldSamples)
        return true
    }

    /// A hold is 0.6 s within 4 pt of `holdPoint`. One task per hold sleeps until the deadline as it moves.
    private func armHold() {
        holdTask?.cancel(); holdTask = nil
        guard canvas?.input.tool == .pen || canvas?.input.tool == .highlighter else { return }
        holdTask = Task { [weak self] in
            while let since = self?.holdSince {
                let wait = since + 0.6 - ProcessInfo.processInfo.systemUptime
                if wait <= 0 { break }
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            guard let self, self.isActive else { return }
            self.holdTask = nil
            self.snapped = self.drawing.previewShape()
            guard let shape = self.snapped else { return }
            self.drawing.pulseShape()
            self.snappedAt?(self.drawing.endPoint ?? self.holdPoint)
            self.heldSamples = []
            self.snapPoint = self.drawing.endPoint ?? self.holdPoint
            if let point = Self.testContinuation(from: self.snapPoint) {
                self.stretched = ShapeRecognizer.stretch(shape, from: self.snapPoint, to: point)
                _ = self.drawing.previewShape(as: self.stretched)
            }
        }
    }

    #if DEBUG
    private var stalled = false
    #endif
    /// UI tests can't move a touch after holding it: where it would have gone.
    private static func testContinuation(from point: CGPoint) -> CGPoint? {
        #if DEBUG
        FoldersFixture.continuation(from: point)
        #else
        nil
        #endif
    }
}
