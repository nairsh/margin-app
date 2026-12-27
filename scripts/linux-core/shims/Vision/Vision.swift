import CoreGraphics
import Foundation

public enum VNRequestTextRecognitionLevel: Int, Sendable { case accurate, fast }
/// Can be made and cancelled (cancellation logic is ours), but never run.
public final class VNRecognizeTextRequest {
    public init() {}
    public var recognitionLevel = VNRequestTextRecognitionLevel.accurate
    public var usesLanguageCorrection = false
    public var results: [VNRecognizedTextObservation]? { appleOnly() }
    public func cancel() {}
}
public final class VNImageRequestHandler {
    public init(cgImage: CGImage) { appleOnly("VNImageRequestHandler") }
    public func perform(_ r: [VNRecognizeTextRequest]) throws { appleOnly() }
}
public final class VNRectangleObservation { private init() { appleOnly() }; public var boundingBox: CGRect { appleOnly() } }
public final class VNRecognizedTextObservation {
    private init() { appleOnly() }
    public var boundingBox: CGRect { appleOnly() }
    public func topCandidates(_ n: Int) -> [VNRecognizedText] { appleOnly() }
}
public final class VNRecognizedText {
    private init() { appleOnly() }
    public var string: String { appleOnly() }
    public var confidence: Float { appleOnly() }
    public func boundingBox(for r: Range<String.Index>) throws -> VNRectangleObservation? { appleOnly() }
}
