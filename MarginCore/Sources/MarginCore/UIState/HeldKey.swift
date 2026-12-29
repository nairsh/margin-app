/// A key that opens and closes one thing, like ⌘K for Quick Open. Held for half a second it repeats, and the repeat would
/// close what the press just opened. A repeat comes soon after the last one and finds things as that one left them.
public struct HeldKeyToggle {
    /// Longer than the keyboard's wait before it repeats (about half a second), with room for a slow frame.
    static let pause = Duration.seconds(1)
    private var last: (at: ContinuousClock.Instant, shown: Bool)?

    public init() {}

    /// Whether it is shown after this press.
    public mutating func press(shown: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        let held = last.map { $0.shown == shown && now - $0.at < Self.pause } ?? false
        let next = held ? shown : !shown
        last = (now, next)
        return next
    }
}
