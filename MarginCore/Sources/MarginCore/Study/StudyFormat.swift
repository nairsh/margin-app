import Foundation

/// Playback speeds offered by the audio player (docs/study-ai.md).
public enum PlaybackSpeed {
    public static let all: [Float] = [1, 1.5, 2]

    /// The next speed in the list, wrapping round. An unknown speed goes back to 1x.
    public static func next(after rate: Float) -> Float {
        guard let i = all.firstIndex(of: rate) else { return all[0] }
        return all[(i + 1) % all.count]
    }

    /// "1x", "1.5x", "2x".
    public static func label(_ rate: Float) -> String {
        rate == rate.rounded() ? "\(Int(rate))x" : "\(rate)x"
    }
}

/// Short, plain labels for the study screens.
public enum StudyFormat {
    /// "0:05", "12:30", "1:02:03". Negative or non-finite input shows "0:00".
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds)) : 0
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Where a recording was written: "Page 3", "Pages 1–4". Nil without a page.
    public static func pages(_ numbers: [Int]) -> String? {
        guard let first = numbers.min(), let last = numbers.max() else { return nil }
        return first == last ? "Page \(first)" : "Pages \(first)–\(last)"
    }

    /// How long until a card is due, for the grade buttons: "now", "10 min", "1 day", "6 days", "2 mo", "1 yr".
    public static func interval(from now: Date, to due: Date) -> String {
        let seconds = due.timeIntervalSince(now)
        guard seconds.isFinite, seconds >= 60 else { return "now" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        let hours = Int((seconds / 3600).rounded())
        if hours < 24 { return "\(hours) h" }
        let days = Int((seconds / 86_400).rounded())
        if days < 31 { return days == 1 ? "1 day" : "\(days) days" }
        if days < 365 { return "\(Int((Double(days) / 30).rounded())) mo" }
        return "\(Int((Double(days) / 365).rounded())) yr"
    }
}
