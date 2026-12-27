"""Test-file lines the Linux type checker needs 6 to 40 seconds each for (a Mac doesn't), with a quick spelling.

Only type annotations and intermediate `let`s are added: the same values are computed, and no expectation is touched.
The line count never changes. A line that is no longer in the file is ignored; the build is just slower.
"""
SLOW_LINES = {
    "ShapeRecognitionTests.swift": [(
        "(0...n).map { k in (c.0 + r * cos(sweep * Double(k) / Double(n)), c.1 + r * sin(sweep * Double(k) / Double(n))) }",
        "(0...n).map { (k: Int) -> (Double, Double) in let a: Double = sweep * Double(k) / Double(n); return (c.0 + r * cos(a), c.1 + r * sin(a)) }",
    )],
    "BenchmarkTests.swift": [("let points = (0..<30).map { j in", "let points = (0..<30).map { (j: Int) -> StrokePoint in")],
    "Sync/ConvergenceTests.swift": [
        ('stuck.append("r\\(r.index): " + r.store.sync.pending', 'var why = "r\\(r.index): "; why += r.store.sync.pending'),
        ('                + " deletes " + r.store.sync', '            why += " deletes "; why += r.store.sync'),
        ('                + " parked " + r.parked.keys.map { "\\($0.kind) \\($0.zone.prefix(8))/\\($0.name.prefix(13)): \\(held[$0] ?? "merges now")" }.sorted().joined(separator: ", "))',
         '            why += " parked "; why += r.parked.keys.map { "\\($0.kind) \\($0.zone.prefix(8))/\\($0.name.prefix(13)): \\(held[$0] ?? "merges now")" }.sorted().joined(separator: ", "); stuck.append(why)'),
    ],
}
