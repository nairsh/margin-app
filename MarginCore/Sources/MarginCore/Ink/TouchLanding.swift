/// What a touch that lands on a page does to the drawing (THE-92). A hand resting beside the Pencil never stops or
/// replaces its stroke; two fingers are a scroll or a pinch, not ink.
public enum TouchLanding: Equatable, Sendable {
    /// A palm or finger beside a Pencil that is drawing, or a finger that doesn't draw.
    case ignore
    /// The touch draws. A Pencil also drops the stroke a finger or palm had begun.
    case draw
    /// Several fingers: drop the stroke the first one began.
    case cancel

    /// - Parameters:
    ///   - pencilDrawing: a Pencil was already down, on this page or another.
    ///   - pencilLanded: one of the new touches is a Pencil.
    ///   - fingers: the fingers now down that would draw with this tool, the new ones included.
    public init(pencilDrawing: Bool, pencilLanded: Bool, fingers: Int) {
        if pencilDrawing { self = .ignore }
        else if pencilLanded { self = .draw }
        else { self = fingers == 0 ? .ignore : fingers == 1 ? .draw : .cancel }
    }
}
