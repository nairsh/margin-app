import CoreGraphics

/// How much of a box the page's tiles have drawn. A tile drawn twice counts once.
public struct TileCover: Sendable {
    private let box: CGRect
    private var drawn: [CGRect] = []

    public init(_ box: CGRect) { self.box = box.isNull ? .zero : box }

    public var isBegun: Bool { !drawn.isEmpty }
    /// Nearly all counts: tile edges are rounded to pixels.
    public var isComplete: Bool {
        isBegun && drawn.reduce(0) { $0 + $1.width * $1.height } >= box.width * box.height * 0.98
    }

    public mutating func add(_ tile: CGRect) {
        guard tile.intersects(box) else { return }
        let part = tile.intersection(box)
        guard !drawn.contains(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(part) }) else { return }
        drawn.removeAll { part.insetBy(dx: -0.5, dy: -0.5).contains($0) }
        drawn.append(part)
    }
}
