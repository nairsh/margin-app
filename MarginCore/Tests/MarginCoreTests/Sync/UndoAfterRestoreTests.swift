import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Undo steps that go back past a version restore, on one device or with edits from a second one that arrive early.
// Found by oracle (k) of the convergence run ("undo did not give back ... (skipped 0)").

/// Draw, move, erase, restore the version from before the move, then undo twice: the second undo takes back the
/// erase, so the stroke must be where it was erased, not where the undone restore had put it.
@Test @MainActor func undoingAnErasePastAnUndoneRestoreGivesBackTheErasedInk() async throws {
    let (d, _, v2) = try await TwoDevices.erasedAndRestored()
    #expect(try d.undo() == [0])
    #expect(try d.ink.isEmpty)
    #expect(try d.undo() == [0])
    try d.expectInk([v2])
}

/// The same steps the other way: redoing the restore gives back the restored ink, not the erased one.
@Test @MainActor func redoingARestorePastAnEraseGivesBackTheRestoredInk() async throws {
    let (d, v1, _) = try await TwoDevices.erasedAndRestored()
    try d.undo(2)
    #expect(try d.redo(2) == [0, 0])
    try d.expectInk([v1])
}

/// The same after a relaunch between the two undos: what the erase expects to find is in undo.json.
@Test @MainActor func undoingAnErasePastAnUndoneRestoreSurvivesRelaunch() async throws {
    let (d, v1, v2) = try await TwoDevices.erased()
    try d.a.save()   // the older entries are encoded before the restore changes them
    try d.restore([v1])
    try d.undo()
    try d.a.save()
    let file = d.a.undoFile()
    try await d.relaunch()
    #expect(d.a.undoFile() == file)
    #expect(try d.undo() == [0])
    try d.expectInk([v2])
}

/// Another device recoloured the stroke before it heard of the erase: undoing the erase keeps that colour, whether
/// the edit arrives before the restore or after it was undone, and puts the stroke where it was erased.
@Test(arguments: [true, false]) @MainActor func undoingAnErasePastAnUndoneRestoreKeepsARemoteRecolour(beforeRestore: Bool) async throws {
    let v1 = inkStroke(1), v2 = v1.moved(by: 20)   // one colour: a restore that writes the colour beats the late edit
    let d = try await TwoDevices([v1])
    try d.onA(.update([v2]))
    try d.toB()
    try d.onB(.update([v2.coloured(red)]))
    try d.onA(.remove([v1.id]))
    if beforeRestore { try d.toA() }
    try d.restore([v1])
    #expect(try d.undo() == [0])
    if !beforeRestore { try d.toA() }
    #expect(try d.ink.isEmpty)
    #expect(try d.undo() == [0])
    try d.expectInk([v2.coloured(red)])
}

/// Another device, which hasn't heard of the erase, gives the stroke the colour our undone restore also had. It is
/// that device's edit, written after ours, so undoing the erase keeps it: who wrote a value counts, not the value.
@Test @MainActor func undoingAnErasePastAnUndoneRestoreKeepsARemoteEditToTheRestoredValue() async throws {
    let (d, _, v2) = try await TwoDevices.erasedAndRestored()
    try d.undo()
    try d.onB(.update([v2.coloured(blue)]))
    try d.toA()
    #expect(try d.ink.isEmpty)
    #expect(try d.undo() == [0])
    try d.expectInk([v2.coloured(blue)])   // where it was erased, in the other device's colour
}

/// A restore made right after opening, before undo.json was read: the stored entries land under it.
@Test @MainActor func undoingAnErasePastARestoreMadeBeforeTheUndoFileLoaded() async throws {
    let (d, v1, v2) = try await TwoDevices.erased()
    try d.a.save()
    try await d.relaunch(load: false)   // the read is still running
    try #require(d.a.undoStack.isEmpty)
    try d.restore([v1])
    await d.a.loadUndo()
    try #require(d.a.undoStack.count == 4)
    #expect(try d.undo(2) == [0, 0])
    try d.expectInk([v2])
}

/// A text box erased while its editor was open, then written back by the open draft: a plain add of an erased id.
@Test @MainActor func undoingAnErasePastAnUndoneTextDraftGivesBackTheErasedText() async throws {
    let t = TextElement(frame: CGRect(x: 0, y: 0, width: 100, height: 20), text: "one")
    let d = try await TwoDevices([.text(t)])
    try d.onA(.remove([t.id]))
    var draft = t
    draft.text = "one two"
    _ = try d.a.commitTextDraft(draft, on: d.page, original: t)
    try #require(try d.ink == [.text(draft)])
    #expect(try d.undo() == [0])
    #expect(try d.ink.isEmpty)
    #expect(try d.undo() == [0])
    try d.expectInk([.text(t)])
}

/// The same with a colour another device gave the erased text box before the draft wrote it back: undoing the erase
/// keeps that colour.
@Test @MainActor func undoingAnErasePastAnUndoneTextDraftKeepsARemoteRecolour() async throws {
    let t = TextElement(frame: CGRect(x: 0, y: 0, width: 100, height: 20), text: "one")
    let d = try await TwoDevices([.text(t)])
    try d.onB(.update([CanvasElement.text(t).coloured(red)]))
    try d.onA(.remove([t.id]))   // the erase is newer: a text edit after it would bring the box back (docs/sync.md)
    try d.toA()
    try #require(try d.ink.isEmpty)
    var draft = t
    draft.text = "one two"
    d.tick()
    _ = try d.a.commitTextDraft(draft, on: d.page, original: t)
    #expect(try d.undo(2) == [0, 0])
    try d.expectInk([CanvasElement.text(t).coloured(red)])
}

/// The list of this device's launches is lost: nothing tells whose value the trash holds, so all of it counts as
/// another device's and comes back, never the other way round.
@Test @MainActor func undoingAnEraseWithoutTheLaunchListTakesTheTrashCopy() async throws {
    let (d, v1, _) = try await TwoDevices.erasedAndRestored()
    try d.undo()
    try d.a.save()
    try FileManager.default.removeItem(at: d.sa.rootURL.appending(path: ".sync/launches.json"))
    try await d.relaunch()
    #expect(d.a.undoStack.count == 3 && d.a.redoStack.count == 1)
    #expect(try d.undo() == [0])
    try d.expectInk([v1])
    #expect(try d.undo(2) == [0, 0])
    #expect(!d.a.canUndo)
}

/// The first launch after an update has no list either. Our older values there may be anyone's, so painting over one
/// must not hand it to the entries; the launch after that remembers how far it couldn't tell.
@Test(arguments: [false, true]) @MainActor func undoAcrossTheUpdateThatStartsTheLaunchList(relaunch: Bool) async throws {
    let (d, v1, v2) = try await TwoDevices.erasedAndRestored()
    try d.a.save()
    try FileManager.default.removeItem(at: d.sa.rootURL.appending(path: ".sync/launches.json"))
    try await d.relaunch()
    if relaunch {
        try d.a.setTitle("U2")
        try d.a.save()
        try await d.relaunch()
        try d.undo()
    }
    try d.restore([v2])
    try d.toB()
    try d.onB(.remove([v1.id]))
    try d.toA()
    try #require(try d.ink.isEmpty)
    try d.undo(3)
    try d.expectInk([v2])
}

/// Every launch that saved something is remembered up to its last save, the newest `maxLaunches` of them.
@Test @MainActor func launchesAreRememberedUpToALimit() throws {
    let root = syncRoot(), copy = syncRoot(), url = root.appending(path: ".sync/launches.json")
    var stamps: [Stamp] = []
    for _ in 0..<3 {
        let t = SyncTracker(rootURL: root)
        for s in stamps { #expect(t.isOurs(s) && !t.isRemote(s)) }
        stamps.append(t.tick())
        #expect(t.isOurs(stamps.last!))
        try t.persist()
        stamps.append(t.tick())
        try t.persist()   // the list was written before this one: the next launch reads clock.json too
    }
    let running = SyncTracker(rootURL: root)
    let saved = running.tick()
    try running.persist()
    try FileManager.default.copyItem(at: root, to: copy)
    let later = running.tick(), there = SyncTracker(rootURL: copy)
    #expect(there.isOurs(saved) && stamps.allSatisfy(there.isOurs))
    #expect(there.isRemote(later), "written on the original after the copy")
    #expect(!there.isOurs(.zero))

    // Full: the oldest launch makes room, and "can't tell" grows over it.
    let fill = (0..<UInt64(SyncTracker.maxLaunches)).map { Stamp(millis: 1000 + $0, counter: 0, replica: 7 + $0) }
    try JSONEncoder().encode([.zero] + fill).write(to: url)
    let full = SyncTracker(rootURL: root)
    #expect(!full.isOurs(fill[0]) && !full.isRemote(fill[0]) && full.isOurs(fill[1]))
    #expect(full.isRemote(Stamp(millis: 1500, counter: 0, replica: 3)))
}

/// The erased stroke was collected for good: undo skips it, nothing
/// comes back under the collected id, and the entries below still run.
@Test @MainActor func undoingAnEraseOfCollectedInkIsSkippedAfterAnUndoneRestore() async throws {
    let clock = FakeTime(epoch)
    let store = try freshStore(now: clock.now, gc: true)
    let (doc, p) = try store.newNotebook("U")
    await doc.loadUndo()
    let s = inkStroke(1), kept = inkStroke(50)
    try doc.apply(.add([s]), to: p)
    try doc.setTitle("U2")
    try doc.apply(.update([s.moved(by: 20)]), to: p)
    try doc.apply(.remove([s.id]), to: p)
    try doc.restore(p, to: [s], paper: doc.notebook.pages[0].paper)
    try doc.undo()
    try doc.save()
    _ = try sendAll(store)
    try store.sync.noteCompleteFetch()
    #expect(try store.collectTombstones().isEmpty)   // starts the tombstone's clock
    clock.ms += SyncGC.horizonMillis + 86_400_000
    try store.sync.noteCompleteFetch()
    #expect(try store.collectTombstones().ids.contains(s.id))
    try #require(try doc.content(for: p).sync?.meta[s.id] == nil)

    #expect(try doc.undo()?.skipped == 1, "the erase")
    #expect(try doc.content(for: p).elements.isEmpty)
    #expect(try doc.undo()?.skipped == 1, "the move")
    #expect(try doc.undo()?.skipped == 0)
    #expect(doc.notebook.title == "U")
    try doc.apply(.add([kept]), to: p)
    #expect(try doc.content(for: p).elements == [kept])
    try checkInvariants(doc)
}

/// A restore that changes the draw order of two neighbours: undo puts both back, not only the lower one.
@Test @MainActor func undoingARestoreThatMovedNeighboursGivesBackTheDrawOrder() async throws {
    let d = try await TwoDevices()
    let e = (0..<5).map { inkStroke(Float($0)) }
    try d.onA(.add(e))
    try d.restore([e[3], e[4], e[0], e[1], e[2]])
    #expect(try d.undo() == [0])
    #expect(try d.ink.map(\.id) == e.map(\.id))
}

/// Random edits, version restores, undos and redos on one page: with no other device, every undo and redo skips
/// nothing and gives back exactly the page it should. MARGIN_UNDO_SEEDS=<n> runs n seeds (default 20).
@Test @MainActor func everyUndoOnOneDeviceIsExact() async throws {
    let seeds = UInt64(ProcessInfo.processInfo.environment["MARGIN_UNDO_SEEDS"] ?? "") ?? 20
    for seed in 0..<seeds {
        let d = try await TwoDevices()
        defer { d.deleteLibraries() }
        var rng = SplitMix64(seed: seed)
        var back: [[CanvasElement]] = [], forward: [[CanvasElement]] = [], seen: [[CanvasElement]] = [[]], log: [String] = []
        func pick(_ e: [CanvasElement]) -> [CanvasElement] { Array(e.shuffled(using: &rng).prefix(Int.random(in: 1...3, using: &rng))) }
        steps: for _ in 0..<150 {
            let now = try d.ink, entries = d.a.undoStack.count
            switch Int.random(in: 0..<12, using: &rng) {
            case 0..<3:
                try d.onA(.add((0..<Int.random(in: 1...3, using: &rng)).map { inkStroke(Float($0), points: 6) }))
                log.append("add")
            case 3 where !now.isEmpty:
                try d.onA(.remove(pick(now).map(\.id)))
                log.append("erase")
            case 4 where !now.isEmpty:
                try d.onA(.update(pick(now).map { $0.moved(by: 5) }))
                log.append("move")
            case 5 where !now.isEmpty:
                guard case .stroke(let s) = now.randomElement(using: &rng)! else { continue }
                let cut = s.points.count / 2
                try d.onA(.replace(remove: [s.id], add: [s.points.prefix(cut), s.points.dropFirst(cut)].filter { !$0.isEmpty }.map {
                    .stroke(Stroke(tool: s.tool, color: s.color, width: s.width, points: Array($0)))
                }))
                log.append("split")
            case 6:
                // A third of them in another draw order (a merge can leave one that no local edit makes).
                var to = seen.randomElement(using: &rng)!
                if Int.random(in: 0..<3, using: &rng) == 0 { to.shuffle(using: &rng) }
                try d.restore(to)
                log.append("restore")
            case 7..<10:
                guard let want = back.popLast() else { continue }
                let skipped = try d.undo()
                log.append("undo")
                #expect(skipped == [0], "seed \(seed): \(log)")
                #expect(try d.ink == want, "seed \(seed): \(log)")
                if try d.ink != want { break steps }
                forward.append(now)
                continue
            default:
                guard let want = forward.popLast() else { continue }
                let skipped = try d.redo()
                log.append("redo")
                #expect(skipped == [0], "seed \(seed): \(log)")
                #expect(try d.ink == want, "seed \(seed): \(log)")
                if try d.ink != want { break steps }
                back.append(now)
                continue
            }
            guard d.a.undoStack.count > entries else { continue }   // nothing changed
            back.append(now)
            forward = []
            seen.append(try d.ink)
        }
    }
}
