/// "About 2 min left" for a long job (Figma B8, S3a), guessed from how long the part that is done took.
public enum TimeLeft {
    /// `fraction`: how much is done, 0 to 1. Nil in the first seconds, when a guess would jump about, and at the end.
    public static func text(fraction: Double, elapsed: Duration) -> String? {
        let seconds = elapsed / .seconds(1)
        guard seconds >= 3, fraction > 0.02, fraction < 1 else { return nil }
        let minutes = (seconds * (1 - fraction) / fraction / 60).rounded(.up)
        return minutes <= 1 ? "Less than 1 min left" : "About \(Int(minutes)) min left"
    }
}
