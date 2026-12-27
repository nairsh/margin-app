import Foundation
import Testing
@testable import MarginCore

/// When the editor saves by itself (THE-8) and what a failing save does (THE-24). Every time is passed in: no sleeps.
struct AutosavePolicyTests {
    private let start = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .milliseconds(Int(seconds * 1000)) }

    // MARK: When to save

    @Test func nothingToSaveWithoutAnEdit() {
        var policy = AutosavePolicy()
        #expect(policy.nextSave == nil)
        policy.gestureBegan()
        policy.gestureEnded(at: at(1))   // a lasso or laser stroke changes nothing
        #expect(policy.nextSave == nil)
    }

    @Test func savesTwoSecondsAfterTheLastEdit() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        #expect(policy.nextSave == at(2))
        policy.edited(at: at(1.5))
        #expect(policy.nextSave == at(3.5))
    }

    @Test func editsCannotPushASavePastTheMaximumDelay() {
        var policy = AutosavePolicy()
        for t in 0...9 { policy.edited(at: at(Double(t))) }
        #expect(policy.nextSave == at(10))
        policy.edited(at: at(14))
        #expect(policy.nextSave == at(10), "already due: the caller saves at once")
    }

    @Test func aStrokeInProgressHoldsTheSaveUntilPenUp() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        policy.gestureBegan()
        #expect(policy.isGestureActive && policy.nextSave == at(30), "not at 2 or 10 s")
        policy.gestureEnded(at: at(5))
        #expect(!policy.isGestureActive && policy.nextSave == at(7), "the pause counts from pen-up")
        policy.gestureBegan()
        policy.gestureEnded(at: at(12))
        #expect(policy.nextSave == at(10), "overdue: saved at this pen-up even if another stroke follows")
    }

    /// One editor serves every window showing the notebook, so two canvases can be drawing at once.
    @Test func everyGestureMustEndAndAStrayEndIsHarmless() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        policy.gestureBegan()
        policy.gestureBegan()
        policy.gestureEnded(at: at(1))
        #expect(policy.isGestureActive && policy.nextSave == at(30))
        policy.gestureEnded(at: at(1))
        policy.gestureEnded(at: at(1))
        #expect(policy.nextSave == at(3))
        policy.gestureBegan()
        #expect(policy.isGestureActive && policy.nextSave == at(30))
    }

    /// A pen-up that never arrives must not stop saving for the rest of the session.
    @Test func aLostPenUpOnlySlowsSavingDown() {
        var policy = AutosavePolicy()
        policy.gestureBegan()   // never ends
        var saves: [Int] = []
        for t in 0..<300 {
            policy.gestureBegan()
            policy.edited(at: at(Double(t)))
            policy.gestureEnded(at: at(Double(t)))
            if let due = policy.nextSave, due <= at(Double(t)) {
                policy.saveStarted(at: at(Double(t)))
                policy.saveSucceeded(stillUnsaved: false, at: at(Double(t)))
                saves.append(t)
            }
        }
        #expect(saves.count == 9, "about every 30 s: \(saves)")
    }

    @Test func aLostPenUpDoesNotStopRetries() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        policy.gestureBegan()
        policy.saveStarted(at: at(30))
        _ = policy.saveFailed(at: at(30))
        #expect(policy.nextSave == at(32))
    }

    // MARK: Edits during a save

    @Test func noSecondSaveWhileOneIsRunning() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        policy.saveStarted(at: at(2))
        policy.edited(at: at(3))
        #expect(policy.isSaving && policy.nextSave == nil)
    }

    @Test func anEditMadeDuringASaveGetsItsOwnDeadline() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        policy.saveStarted(at: at(10))
        policy.edited(at: at(10.5))
        policy.saveSucceeded(stillUnsaved: true, at: at(11))
        #expect(policy.nextSave == at(12.5))
        for t in 12...20 { policy.edited(at: at(Double(t))) }
        #expect(policy.nextSave == at(20.5), "10 s after the first edit that save missed")
    }

    @Test func aSaveThatWroteEverythingLeavesNothingToDo() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        policy.saveStarted(at: at(2))
        policy.edited(at: at(2.1))   // made before the snapshot was taken, so it was written too
        policy.saveSucceeded(stillUnsaved: false, at: at(3))
        #expect(policy.nextSave == nil && !policy.isSaving)
        policy.edited(at: at(60))
        #expect(policy.nextSave == at(62), "an old deadline must not make the next edit save at once")
    }

    /// Sync can change the document without the editor seeing an edit.
    @Test func aDocumentStillUnsavedWithoutAnEditIsSavedAfterThePause() {
        var policy = AutosavePolicy()
        policy.saveStarted(at: at(0))
        policy.saveSucceeded(stillUnsaved: true, at: at(1))
        #expect(policy.nextSave == at(3))
    }

    // MARK: Failures

    @Test func retriesSlowDownAndTheErrorIsReportedOnce() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        var now = 2.0
        var reports = 0
        for delay in [2.0, 10, 30, 30, 30] {
            policy.saveStarted(at: at(now))
            if policy.saveFailed(at: at(now)) { reports += 1; policy.userTold() }
            #expect(policy.nextSave == at(now + delay))
            now += delay
        }
        #expect(reports == 1)
    }

    @Test func editsNeitherHurryNorPostponeARetry() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        for t in [2.0, 4] { policy.saveStarted(at: at(t)); _ = policy.saveFailed(at: at(t)) }
        for t in 5...13 {
            policy.gestureBegan()
            policy.edited(at: at(Double(t)))
            policy.gestureEnded(at: at(Double(t)))
            #expect(policy.nextSave == at(14))
        }
    }

    @Test func aFailedSaveKeepsItsEditsUnsaved() {
        var policy = AutosavePolicy()
        policy.saveStarted(at: at(0))   // an explicit save of a change the editor never saw
        let news = policy.saveFailed(at: at(0))
        #expect(news)
        #expect(policy.nextSave == at(2))
    }

    @Test func successEndsTheFailureEpisode() {
        var policy = AutosavePolicy()
        policy.edited(at: at(0))
        for t in [2.0, 4, 14] { policy.saveStarted(at: at(t)); _ = policy.saveFailed(at: at(t)); policy.userTold() }
        policy.saveStarted(at: at(44))
        policy.edited(at: at(44.5))
        policy.saveSucceeded(stillUnsaved: true, at: at(45))
        #expect(policy.nextSave == at(46.5), "the normal pause again, not a retry delay")
        policy.saveStarted(at: at(46.5))
        let news = policy.saveFailed(at: at(46.5))
        #expect(news, "a new episode is reported")
        #expect(policy.nextSave == at(48.5), "and starts at the shortest delay")
    }

    // MARK: Whole sessions, driven the way the editor drives the policy

    /// Writes strokes back to back and returns the times saves started and how many errors were shown.
    private func write(seconds: Double, stroke: Double, gap: Double, saveTime: Double = 0.3,
                       diskFull: (Double) -> Bool = { _ in false }) -> (saves: [Double], reports: Int, worstLoss: Double) {
        var policy = AutosavePolicy()
        var saves: [Double] = [], reports = 0, worst = 0.0
        var saveEnds: Double?, snapshot = 0
        var edits: [Double] = [], written = 0   // written: how many edits are on disk
        var penDownUntil: Double?, nextPenDown = 0.0
        for step in 0...Int(seconds * 100) {
            let now = Double(step) / 100
            if let up = penDownUntil, now >= up {
                edits.append(now)
                policy.edited(at: at(now))
                policy.gestureEnded(at: at(now))
                penDownUntil = nil
                nextPenDown = now + gap
            } else if penDownUntil == nil, now >= nextPenDown {
                policy.gestureBegan()
                penDownUntil = now + stroke
            }
            if let end = saveEnds, now >= end {
                saveEnds = nil
                if diskFull(now) { if policy.saveFailed(at: at(now)) { reports += 1; policy.userTold() } }
                else { written = snapshot; policy.saveSucceeded(stillUnsaved: written < edits.count, at: at(now)) }
            }
            if let due = policy.nextSave, due <= at(now) {
                policy.saveStarted(at: at(now))
                saves.append(now)
                snapshot = edits.count
                saveEnds = now + saveTime
            }
            if written < edits.count { worst = max(worst, now - edits[written]) }
        }
        return (saves, reports, worst)
    }

    @Test(arguments: [(0.4, 0.2), (1.5, 1.9), (3, 0.1)])
    func continuousWritingNeverRisksMuchMoreThanTenSeconds(stroke: Double, gap: Double) {
        let session = write(seconds: 300, stroke: stroke, gap: gap)
        // The cap, plus the stroke that was being drawn when it passed, plus the write itself.
        #expect(session.worstLoss <= 10 + stroke + gap + 0.3 + 0.05, "\(session.worstLoss)")
        // The 10 s run from the first stroke a save missed to the next pen-up, so long strokes stretch the rhythm.
        #expect((300 / (10 + 2 * (stroke + gap)) - 1...31).contains(Double(session.saves.count)), "\(session.saves.count) saves")
    }

    @Test func aFullDiskAlertsOnceWhileTheUserKeepsWriting() {
        let session = write(seconds: 600, stroke: 0.4, gap: 0.2, diskFull: { _ in true })
        #expect(session.reports == 1)
        #expect(session.saves.count <= 25, "\(session.saves.count) tries in 10 minutes")
    }

    @Test func savingResumesWhenSpaceComesBack() {
        let session = write(seconds: 300, stroke: 0.4, gap: 0.2, diskFull: { $0 < 100 || (200..<220).contains($0) })
        #expect(session.reports == 2, "one per episode")
        let resumed = session.saves.filter { $0 > 140 && $0 < 200 }
        #expect(resumed.count >= 5, "back to the normal rhythm: \(resumed)")
    }
}
