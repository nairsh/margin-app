import CoreGraphics

/// Which elements of a page may touch an area: a uniform grid over their bounds. Cell `c` holds
/// `entries[offsets[c]..<offsets[c + 1]]` (one flat array, no dictionary and no allocation per cell).
struct PageSpatialIndex: Sendable {
    private static let cellSize: CGFloat = 64
    private static let maxCellsPerElement = 64
    private static let maxGridCells = 16_384

    /// The grid's columns and rows, in cells from the page origin.
    private var columns = 0..<0
    private var rows = 0..<0
    private var offsets: [Int] = []
    private var entries: [Int] = []
    /// Elements that span too many cells or lie far off the page: candidates for every query.
    private var oversized: [Int] = []

    init(elements: [CanvasElement]) {
        var footprints: [(index: Int, x: ClosedRange<Int>, y: ClosedRange<Int>)] = []
        footprints.reserveCapacity(elements.count)
        for (index, element) in elements.enumerated() {
            let bounds = element.bounds
            guard !bounds.isNull, bounds.isFinite else { continue }
            if let x = Self.cells(bounds.minX, bounds.maxX), let y = Self.cells(bounds.minY, bounds.maxY),
               x.count * y.count <= Self.maxCellsPerElement {
                footprints.append((index, x, y))
            } else {
                oversized.append(index)
            }
        }
        guard let first = footprints.first else { return }
        var minX = first.x.lowerBound, maxX = first.x.upperBound, minY = first.y.lowerBound, maxY = first.y.upperBound
        for f in footprints {
            minX = min(minX, f.x.lowerBound); maxX = max(maxX, f.x.upperBound)
            minY = min(minY, f.y.lowerBound); maxY = max(maxY, f.y.upperBound)
        }
        guard (maxX - minX + 1) * (maxY - minY + 1) <= Self.maxGridCells else {
            oversized += footprints.map(\.index)   // a few strokes very far apart
            return
        }
        let columns = minX..<(maxX + 1), rows = minY..<(maxY + 1)
        func forEachCell(_ x: ClosedRange<Int>, _ y: ClosedRange<Int>, _ body: (Int) -> Void) {
            for row in y {
                for column in x { body((row - minY) * columns.count + column - minX) }
            }
        }

        var offsets = [Int](repeating: 0, count: columns.count * rows.count + 1)
        for f in footprints { forEachCell(f.x, f.y) { offsets[$0 + 1] += 1 } }
        for cell in offsets.indices.dropFirst() { offsets[cell] += offsets[cell - 1] }
        var entries = [Int](repeating: 0, count: offsets.last!)
        var next = offsets
        for f in footprints {
            forEachCell(f.x, f.y) { cell in
                entries[next[cell]] = f.index
                next[cell] += 1
            }
        }
        (self.columns, self.rows, self.offsets, self.entries) = (columns, rows, offsets, entries)
    }

    /// The elements whose cells overlap `rect`, once each, in draw order.
    func candidateIndices(intersecting rect: CGRect) -> [Int] {
        guard !rect.isNull, !rect.isEmpty, rect.isFinite else { return [] }
        var result = oversized
        if let x = Self.cells(rect.minX, rect.maxX, in: columns), let y = Self.cells(rect.minY, rect.maxY, in: rows) {
            for row in y {
                let start = (row - rows.lowerBound) * columns.count - columns.lowerBound
                result += entries[offsets[start + x.lowerBound]..<offsets[start + x.upperBound + 1]]
            }
        }
        result.sort()
        var last = -1
        result.removeAll { index in
            defer { last = index }
            return index == last
        }
        return result
    }

    /// The cells from `lower` to `upper` that are in `window`; nil when there are none. Without a window: nil when they
    /// lie too far off the page. The limits are applied before `Int(_:)`, which traps on huge coordinates (e.g. 1e30).
    private static func cells(_ lower: CGFloat, _ upper: CGFloat, in window: Range<Int>? = nil) -> ClosedRange<Int>? {
        var first = (lower / cellSize).rounded(.down), last = (upper / cellSize).rounded(.down)
        if let window {
            first = max(first, CGFloat(window.lowerBound))
            last = min(last, CGFloat(window.upperBound - 1))
        } else if first < -4096 || last > 4096 {
            return nil
        }
        return first <= last ? Int(first)...Int(last) : nil
    }
}

private extension CGRect {
    var isFinite: Bool { origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite }
}
