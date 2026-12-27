/// VoiceOver wording shared by the app's controls (docs/UI/implementation-plan.md §3).
public enum AccessibilityLabelRule {
    /// A state value made of parts in a fixed order, skipping nils and blanks: `["Current page", nil]` → "Current page".
    public static func value(_ parts: [String?]) -> String {
        parts.compactMap { $0.map(cleaned) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// A list of counts, e.g. "3 items" or "1 item". Used where VoiceOver reads a count without the visible text.
    public static func count(_ n: Int, singular: String, plural: String) -> String { "\(n) \(n == 1 ? singular : plural)" }

    /// Trims an accessibility label and collapses inner line breaks, so VoiceOver never reads a label as empty
    /// when the visible text was only whitespace.
    static func cleaned(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
