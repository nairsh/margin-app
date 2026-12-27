// Compiled into MarginCore and into the tests: each module's own version wins over Foundation's.
import Foundation

extension CGRect {
    /// Foundation on Linux joins the two and compares the result with `==`, so rounding turns a yes into a no.
    func contains(_ other: CGRect) -> Bool {
        !isNull && !other.isNull && other.minX >= minX && other.maxX <= maxX && other.minY >= minY && other.maxY <= maxY
    }
}
