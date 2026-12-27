/// Decides when an open notebook saves by itself. It does no work and reads no clock: the editor reports what
/// happens (edits, strokes, saves) with the time, and asks `nextSave` when to write.
///
/// - A save comes 2 s after the user stops, and at most 10 s after the oldest unsaved edit (at the next pen-up).
/// - A failing save is retried after 2, 10, then every 30 s, and each cause is reported once until a save succeeds.
///
/// It never says what is saved. `NotebookDocument.hasUnsavedChanges` does; this only holds times.
struct AutosavePolicy: Sendable {
    typealias Instant = ContinuousClock.Instant

    /// Quiet time after the last edit or stroke.
    static let pause: Duration = .seconds(2)
    /// The longest an edit waits while the user keeps writing.
    static let maxDelay: Duration = .seconds(10)
    /// The longest an edit waits for a pen-up. Only a very long stroke, or a pen-up that got lost, reaches it.
    /// Saving then is safe: the stroke being drawn isn't in the document yet.
    static let maxDelayDuringGesture: Duration = .seconds(30)
    /// Wait after the first, second, and every later failure in a row.
    static let retryDelays: [Duration] = [.seconds(2), .seconds(10), .seconds(30)]

    /// A save is running. Edits made now belong to the next one.
    private(set) var isSaving = false
    /// The oldest edit no save has picked up.
    private var unsavedSince: Instant?
    /// The oldest edit in the running save; it goes back to `unsavedSince` if that save fails.
    private var savingSince: Instant?
    private var lastActivity: Instant?
    private var gestures = 0
    /// Failures in a row: one episode. 0 after a success.
    private var failures = 0
    private var retryAt: Instant?
    /// What is failing now, and the causes the user has seen in this episode.
    private var cause: String?
    private var toldCauses: Set<String> = []

    init() {}

    /// A stroke is being drawn; its ink isn't in the document yet.
    var isGestureActive: Bool { gestures > 0 }

    /// When to save. A time in the past means now. nil: nothing to save, or a save is running. While a stroke
    /// is drawn it is `maxDelayDuringGesture` at the earliest. Ask again after every call below.
    var nextSave: Instant? {
        guard !isSaving, let unsavedSince, let lastActivity else { return nil }
        // While saves fail, edits neither hurry nor postpone the retry.
        let due = retryAt ?? min(lastActivity + Self.pause, unsavedSince + Self.maxDelay)
        return isGestureActive ? max(due, unsavedSince + Self.maxDelayDuringGesture) : due
    }

    mutating func edited(at now: Instant) {
        unsavedSince = unsavedSince ?? now
        lastActivity = now
    }

    mutating func gestureBegan() { gestures += 1 }

    mutating func gestureEnded(at now: Instant) {
        gestures = max(0, gestures - 1)
        lastActivity = now
    }

    mutating func saveStarted(at now: Instant) {
        isSaving = true
        savingSince = unsavedSince ?? now
        unsavedSince = nil
    }

    /// `stillUnsaved`: the document changed after the saved state was captured (`hasUnsavedChanges`).
    mutating func saveSucceeded(stillUnsaved: Bool, at now: Instant) {
        isSaving = false
        savingSince = nil
        failures = 0
        retryAt = nil
        cause = nil
        toldCauses = []
        if !stillUnsaved {
            unsavedSince = nil
        } else if unsavedSince == nil {
            // Changed by something other than the editor (sync).
            edited(at: now)
        }
    }

    /// True when the user hasn't been told about this `cause` since the last success. Call `userTold` once they
    /// have been; a failure nobody could show stays news. `cause` names the kind of error, not the file.
    mutating func saveFailed(at now: Instant, cause: String = "") -> Bool {
        isSaving = false
        unsavedSince = savingSince ?? unsavedSince ?? now
        savingSince = nil
        lastActivity = lastActivity ?? now
        retryAt = now + Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
        failures += 1
        self.cause = cause
        return !toldCauses.contains(cause)
    }

    mutating func userTold() { if let cause { toldCauses.insert(cause) } }

    /// Someone new is listening (the notebook was reopened) and has seen nothing. True: saves are failing, tell them.
    mutating func listenerChanged() -> Bool {
        toldCauses = []
        return cause != nil
    }
}
