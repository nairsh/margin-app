import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Undo with a second device (A undoes, B edits). Whose value an undone erase brings back: B's when B wrote it after
// the undo entry was made, else the entry's own, whatever sync's trash holds.

/// erase(v2), restore(v1), the OTHER device erases the restored stroke, undo x2.
@Test @MainActor func undoingAnErasePastARestoreTheOtherDeviceErased() async throws {
    let (d, v1, v2) = try await TwoDevices.erasedAndRestored()
    try d.toB()
    try d.onB(.remove([v1.id]))
    try d.toA()
    try d.undo(2)
    try d.expectInk([v2])
}

/// The redo mirror: undo restore, undo erase (v2 live), other device erases, redo x2 -> v1 wanted.
@Test @MainActor func redoingARestorePastAnEraseTheOtherDeviceRepeated() async throws {
    let (d, v1, v2) = try await TwoDevices.erasedAndRestored()
    try d.undo(2)
    try #require(try d.ink == [v2])
    try d.toB()
    try d.onB(.remove([v1.id]))
    try d.toA()
    try d.redo(2)
    try d.expectInk([v1])
}

/// Remote red reaches the trash; relaunch; restore and undo it before undo.json was read; undo the erase: red wanted.
@Test(arguments: [true, false]) @MainActor func undoingAnErasePastARestoreUndoneBeforeTheUndoFileLoaded(loadFirst: Bool) async throws {
    let (d, v1, v2) = try await TwoDevices.erased(recolouredByB: true)
    try d.toA()
    try d.a.save()
    try await d.relaunch(load: loadFirst)
    try d.restore([v1])
    try d.undo()
    await d.a.loadUndo()
    try d.undo()
    try d.expectInk([v2.coloured(red)])
}

/// Killed right after an autosave, once the restore and its undo have written over the other device's red. The erase's
/// step took the red over; if undo.json were behind the page (THE-71), undoing the erase would give green, for everyone.
@Test @MainActor func undoingAnEraseAfterAKillKeepsARemoteRecolour() async throws {
    let (d, v1, v2) = try await TwoDevices.erased(recolouredByB: true)
    try d.toA()
    try await d.a.saveInBackground()
    try d.restore([v1])
    try d.undo()
    try await d.a.saveInBackground()
    try d.onA(.add([inkStroke(9)]))   // never saved
    try await d.relaunch()
    try d.undo()
    try d.expectInk([v2.coloured(red)])
    try d.toB()
    #expect(try d.b.content(for: d.page).elements == [v2.coloured(red)])
}

/// Two restores, then the other device's erase between: E1's stored value is overwritten.
@Test @MainActor func undoingAnErasePastTwoRestoresAndARemoteErase() async throws {
    let v0 = inkStroke(1, color: red), v1 = v0.moved(by: 10).coloured(blue), v2 = v0.moved(by: 20).coloured(green)
    let d = try await TwoDevices([v0])
    try d.onA(.update([v1]))
    try d.onA(.update([v2]))
    try d.onA(.remove([v0.id]))
    try d.restore([v1])
    try d.toB()
    try d.onB(.remove([v0.id]))
    try d.toA()
    try d.restore([v0])
    try d.undo(3)
    try d.expectInk([v2])
}

/// The other device writes the restored colour while the restored stroke is LIVE, then restore and erase are undone.
@Test @MainActor func undoingAnEraseKeepsARemoteEditToTheRestoredValueWhileItWasLive() async throws {
    let (d, _, v2) = try await TwoDevices.erasedAndRestored()
    try d.onB(.update([v2.coloured(blue)]))   // hasn't heard of erase or restore
    try d.toA()
    try d.undo(2)
    try d.expectInk([v2.coloured(blue)])
}

/// erase(v2), restore(v1), pixel erase, the other device erases a piece: undo x3.
@Test @MainActor func undoingAnErasePastABlockedPixelErase() async throws {
    let (d, v1, v2) = try await TwoDevices.erasedAndRestored(points: 6)
    let p1 = inkStroke(1, color: blue), p2 = inkStroke(5, color: blue)
    try d.onA(.replace(remove: [v1.id], add: [p1, p2]))
    try d.toB()
    try d.onB(.remove([p2.id]))
    try d.toA()
    try d.undo(3)
    let got = try d.ink
    #expect(got.first { $0.id == v1.id } == v2, "got \(brief(got)) want \(brief([v2]))")
}

/// Restore before undo.json is read, undo after: the entry never took the other device's colour.
@Test @MainActor func undoingAnErasePastARestoreMadeBeforeTheUndoFileLoadedKeepsARemoteRecolour() async throws {
    let (d, v1, v2) = try await TwoDevices.erased(recolouredByB: true)
    try d.toA()
    try d.a.save()
    try await d.relaunch(load: false)
    try d.restore([v1])
    await d.a.loadUndo()
    try d.undo(2)
    try d.expectInk([v2.coloured(red)])
}

/// erase(v), restore(v), move, the other device erases, restore(v), undo everything back to the erase: v wanted.
@Test @MainActor func undoingAnErasePastOurOwnMoveAndARemoteErase() async throws {
    let v = inkStroke(1)
    let d = try await TwoDevices([v])
    try d.onA(.remove([v.id]))
    try d.restore([v])
    try d.onA(.update([v.moved(by: 20)]))
    try d.toB()
    try d.onB(.remove([v.id]))
    try d.toA()
    try d.restore([v])
    try d.undo(4)
    try d.expectInk([v])
}

/// The redo mirror: the older value is redone past our own move, with the other device erasing in between.
@Test @MainActor func redoingARestorePastOurOwnMoveAndARemoteErase() async throws {
    let (d, v1, _) = try await TwoDevices.erasedAndRestored()
    try d.undo(3)   // v1, before the move
    try #require(try d.ink == [v1])
    try d.redo()    // the move
    try d.toB()
    try d.onB(.remove([v1.id]))
    try d.toA()
    try d.redo(2)
    try d.expectInk([v1])
}

/// A pixel erase of a restored stroke, undone and redone, with the other device erasing the stroke in between.
@Test @MainActor func undoingAnErasePastAPixelEraseAndARemoteErase() async throws {
    let (d, v1, v2) = try await TwoDevices.erasedAndRestored(points: 6)
    try d.onA(.replace(remove: [v1.id], add: [inkStroke(1, color: blue), inkStroke(5, color: blue)]))
    #expect(try d.undo() == [0])
    try #require(try d.ink == [v1])
    try d.toB()
    try d.onB(.remove([v1.id]))
    try d.toA()
    try d.undo(2)
    try d.expectInk([v2])
}

/// The other device's colour arrives while the restored stroke is on the page and we paint over it: undoing the erase
/// still gives that colour back, after a relaunch too.
@Test(arguments: [true, false]) @MainActor func undoingAnEraseKeepsARemoteColourWePaintedOver(relaunch: Bool) async throws {
    let (d, v1, v2) = try await TwoDevices.erasedAndRestored()
    try d.toB()
    try d.onB(.update([v1.coloured(red)]))
    try d.toA()
    try d.onA(.update([v1.coloured(.black)]))
    try d.toB()
    try d.onB(.remove([v1.id]))
    try d.toA()
    if relaunch {
        try d.a.save()
        try await d.relaunch()
    }
    try d.undo(3)
    try d.expectInk([v2.coloured(red)])
}

/// The editor is let go and the notebook opened again in the same launch, as for a hidden tab (`EditorHolds`).
@MainActor private func letGoAndReopen(_ d: TwoDevices, load: Bool = true) async throws {
    try d.a.save()
    #expect(d.a.isOnDisk)
    weak let old = d.a
    d.a = d.b
    #expect(old == nil)
    d.a = try d.sa.openNotebook(d.id)
    if load { await d.a.loadUndo() }
}

/// The same with the editor let go and opened again, in one launch. `unread`: we paint before the stored steps are read;
/// until they are, the document holds what they must take over and can't go.
@Test(arguments: [false, true]) @MainActor func undoKeepsARemoteColourAfterTheEditorWasLetGo(unread: Bool) async throws {
    let (d, v1, v2) = try await TwoDevices.erasedAndRestored()
    try d.toB()
    try await letGoAndReopen(d, load: !unread)
    try d.onB(.update([v1.coloured(red)]))
    try d.toA()
    try d.onA(.update([v1.coloured(.black)]))
    if unread {
        try d.a.save()
        #expect(!d.a.isOnDisk)
        await d.a.loadUndo()
    }
    try await letGoAndReopen(d)
    try d.toB()
    try d.onB(.remove([v1.id]))
    try d.toA()
    try d.undo(3)
    try d.expectInk([v2.coloured(red)])
}

/// A library copied to a second device (a backup, Quick Start) while the app runs on the first: what the first draws
/// later, in that same launch, is another device's work there, and what it drew before is not. `hops`: a copy of the copy.
@Test(arguments: [1, 2], [false, true]) @MainActor func undoOnACopiedLibraryKeepsTheOriginalsLaterEdits(hops: Int, relaunch: Bool) async throws {
    for restore in [false, true] { try await undoOnACopy(hops: hops, relaunch: relaunch, restore: restore) }
}

@MainActor private func undoOnACopy(hops: Int, relaunch: Bool, restore: Bool) async throws {
    let v1 = inkStroke(1, color: blue), v2 = v1.moved(by: 20).coloured(green)
    let d = try await TwoDevices([v1])
    try d.onA(.update([v2]))
    try d.a.save()
    var roots: [URL] = [d.sa.rootURL], stores = [d.sa], docs = [d.a]
    for _ in 0..<hops {
        let root = syncRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Not the whole folder: its caches are being written in the background.
        for f in ["Notebooks", ".sync"] { try FileManager.default.copyItem(at: roots.last!.appending(path: f), to: root.appending(path: f)) }
        roots.append(root)
        stores.append(try freshStore(root, now: d.clock.now))
        docs.append(try stores.last!.openNotebook(d.id))
        await docs.last!.loadUndo()
        d.tick()
        try docs.last!.apply(.add([inkStroke(90)]), to: d.page)   // each copy goes on by itself
        try docs.last!.save()
    }
    // Every earlier library goes on in the launch that was copied: the original recolours, a middle copy moves.
    try d.onA(.update([v2.coloured(red)]))
    if hops == 2 {
        d.tick()
        try docs[1].apply(.update([v2.moved(by: 40)]), to: d.page)
    }
    let want = hops == 2 ? v2.moved(by: 40).coloured(red) : v2.coloured(red)
    if relaunch {
        stores[hops] = try freshStore(roots[hops], now: d.clock.now)
        docs[hops] = try stores[hops].openNotebook(d.id)
        await docs[hops].loadUndo()
    }
    let (store, doc) = (stores[hops], docs[hops])
    d.tick()
    try doc.apply(.remove([v1.id]), to: d.page)
    for i in 0..<hops { try push(stores[i], docs[i], into: store, doc) }
    if restore {
        d.tick()
        try doc.restore(d.page, to: [v1], paper: doc.notebook.pages[0].paper)
        d.tick()
        try doc.undo()
    }
    d.tick()
    #expect(try doc.undo()?.skipped == 0)
    let got = try doc.content(for: d.page).elements.filter { $0.id == v1.id }
    #expect(got == [want], "got \(brief(got)) want \(brief([want])), restore \(restore)")
}

/// The redo stack takes over what is written over too. B paints the stroke the colour it already has, so our undo of
/// the recolour goes through over B's write; the restore redone later still gives B's colour.
@Test @MainActor func redoingARestoreKeepsARemoteColourOurUndoWroteOver() async throws {
    let v0 = inkStroke(1, color: blue), v1 = v0.coloured(green), v2 = v0.moved(by: 20).coloured(red)
    let d = try await TwoDevices([v0])
    try d.onA(.update([v1]))
    try d.onA(.remove([v0.id]))
    try d.restore([v2])
    try d.undo(2)
    try #require(try d.ink == [v1])
    try d.toB()
    try d.onB(.update([v1.coloured(.black)]))
    try d.onB(.update([v1]))
    try d.toA()
    try d.undo()
    try #require(try d.ink == [v0])
    #expect(try d.redo(3) == [0, 0, 0])
    try d.expectInk([v2.coloured(green)])
}

private struct Won { var step: Int; var value: CanvasElement }
/// `whole`: a pixel erase (or its undo), all or nothing.
private struct Entry { var before: [CanvasElement]; var after: [CanvasElement]; var step: Int; var whole = false }

/// A draws, erases, restores, undoes; B recolours, moves (and maybe erases), mostly with unique values.
@MainActor private func hunt(seeds: Range<UInt64>, steps: Int, erases: Bool, texts: Bool, relaunch: Bool, early: Bool, label: String) async throws {
    var revived = 0, remoteKept = 0, ordered = 0, echoes = 0, runsBad = 0, kinds: [String: Int] = [:], sample: [String: String] = [:]
    for seed in seeds {
        var rng = SplitMix64(seed: seed &+ 77_000)
        let d = try await TwoDevices((0..<3).map { inkStroke(Float($0 * 10)) })
        defer { d.deleteLibraries() }
        let skew = Int64([-20_000, 0, 0, 20_000].randomElement(using: &rng)!)
        var burst = 0, burstUndo = true, unread = false, heldFwd: [Entry] = [], versionAtOpen = 0
        var stackOps = 0, step = 0, unique: Float = 0, log: [String] = [], won: [UUID: [ElementGroup: [Won]]] = [:]
        var back: [Entry] = [Entry(before: [], after: try d.ink, step: 0)], fwd: [Entry] = [], seen: [[CanvasElement]] = [try d.ink]
        func u() -> Float { unique += 0.25; return unique }
        func colour() -> ColorRGBA { let n = Int(u() * 4); return ColorRGBA(r: UInt8(n % 251), g: UInt8(n / 251 % 251), b: UInt8.random(in: 0...250, using: &rng)) }
        func short(_ i: UUID) -> String { String(i.uuidString.prefix(4)) }
        func pick(_ e: [CanvasElement], _ n: Int = 2) -> [CanvasElement] { Array(e.shuffled(using: &rng).prefix(Int.random(in: 1...n, using: &rng))) }
        func change(_ e: CanvasElement) -> CanvasElement {
            if case .text(var t) = e, Int.random(in: 0..<3, using: &rng) == 0 { t.text = "w\(u())"; return .text(t) }
            return Bool.random(using: &rng) ? e.moved(by: u() + 0.125) : e.coloured(colour())
        }
        func bad(_ k: String, _ s: String) {
            kinds[k, default: 0] += 1
            if sample[k] == nil { sample[k] = "seed \(seed) step \(step): \(s)\n      " + log.suffix(22).joined(separator: "\n      ") }
        }
        let before = kinds.values.reduce(0, +)
        steps: for _ in 0..<steps {
            step += 1; d.clock.ms += UInt64.random(in: 1...2000, using: &rng); d.clockB.ms = UInt64(Int64(d.clock.ms) + skew)
            let step0 = stackOps
            let now = try d.ink, entries = d.a.undoStack.count
            var whole = false
            var roll = Int.random(in: 0..<36, using: &rng)
            if unread, Int.random(in: 0..<4, using: &rng) == 0 {
                let quiet = d.a.undoStack.isEmpty && d.a.redoStack.isEmpty && versionAtOpen == step0
                await d.a.loadUndo(); unread = false; log.append("A undo.json read")
                if quiet { fwd = heldFwd }
                if d.a.undoStack.count != back.count || d.a.redoStack.count != fwd.count { bad("late load stack", "\(d.a.undoStack.count) \(back.count)"); break steps }
                continue
            }
            if burst > 0 { burst -= 1; if Int.random(in: 0..<5, using: &rng) > 0 { roll = 13 } }
            else if Int.random(in: 0..<12, using: &rng) == 0 { burst = Int.random(in: 2...6, using: &rng); burstUndo = Int.random(in: 0..<10, using: &rng) < 7 }
            switch roll {
            case 0..<3:
                let n: CanvasElement = texts && Bool.random(using: &rng) ? .text(TextElement(frame: CGRect(x: 0, y: 0, width: 100, height: 20), text: "t\(u())")) : inkStroke(100 + u())
                try d.a.apply(.add([n]), to: d.page); log.append("A add \(short(n.id))")
            case 3..<7 where !now.isEmpty:
                let p = pick(now); try d.a.apply(.remove(p.map(\.id)), to: d.page); log.append("A erase \(p.map { short($0.id) })")
            case 7..<9 where !now.isEmpty:
                let p = pick(now).map(change); try d.a.apply(.update(p), to: d.page); log.append("A update \(p.map { short($0.id) }) \(brief(p))")
            case 9 where !now.isEmpty:
                let s = now.randomElement(using: &rng)!, n = [inkStroke(200 + u()), inkStroke(300 + u())]
                whole = true
                try d.a.apply(.replace(remove: [s.id], add: n), to: d.page); log.append("A split \(short(s.id)) -> \(n.map { short($0.id) })")
            case 10..<13:
                let t = seen.randomElement(using: &rng)!
                try d.a.restore(d.page, to: t, paper: d.a.notebook.pages[0].paper); log.append("A restore \(t.map { short($0.id) }) \(brief(t))")
            case 13..<24:
                let undoing = burst > 0 ? burstUndo : Int.random(in: 0..<10, using: &rng) < 7
                guard undoing ? d.a.canUndo : d.a.canRedo else { continue }
                stackOps += 1
                let e = undoing ? back.removeLast() : fwd.removeLast()
                let pre = try d.a.content(for: d.page), to = undoing ? d.a.redoStack.count : d.a.undoStack.count
                let r = undoing ? try d.a.undo() : try d.a.redo()
                let post = try d.ink
                log.append("A \(undoing ? "undo" : "redo") skipped \(r?.skipped ?? -1): \(post.map { short($0.id) })")
                if (undoing ? d.a.redoStack.count : d.a.undoStack.count) > to {
                    let inverse = Entry(before: now, after: post, step: step, whole: e.whole)
                    if undoing { fwd.append(inverse) } else { back.append(inverse) }
                }
                // Everything the edit took off is back, unless a pixel erase was skipped as a whole.
                let here = Set(now.map(\.id)), taken = Set(e.before.map(\.id)).subtracting(e.after.map(\.id)).subtracting(here)
                let missing = taken.subtracting(post.map(\.id))
                if !missing.isEmpty, !(e.whole && (r?.skipped ?? 0) > 0) { bad("missing", "\(missing.map(short)) skipped \(r?.skipped ?? -1)") }
                // And right above the element it was above, if that one is there.
                for x in taken.subtracting(missing) {
                    let i = e.before.firstIndex { $0.id == x }!, under = i > 0 ? e.before[i - 1].id : nil
                    if let under, !post.contains(where: { $0.id == under }) { continue }
                    let below = post.prefix { $0.id != x }.last { here.contains($0.id) || $0.id == under }?.id
                    ordered += 1
                    if below != under { bad("draw order", "\(short(x)) is above \(below.map(short) ?? "nothing"), not \(under.map(short) ?? "nothing")") }
                }
                for x in post {
                    guard let copy = pre.sync?.removed.first(where: { $0.id == x.id }), let m = pre.sync?.meta[x.id] else { continue }
                    revived += 1
                    guard let was = e.before.first(where: { $0.id == x.id }) else { bad("unexpected", short(x.id)); continue }
                    for g in ElementGroup.allCases {
                        if m[g].replica == d.sb.sync.clock.last.replica, x.differs(g, from: copy) {
                            bad("REMOTE LOST", "\(short(x.id)) \(g): got \(brief([x])) trash \(brief([copy]))")
                        }
                        let w = won[x.id]?[g]?.last(where: { $0.step > e.step })
                        if w != nil { remoteKept += 1 }
                        if x.differs(g, from: w?.value ?? was) {
                            bad(w == nil ? "own value wrong" : "remote value wrong", "\(short(x.id)) \(g): got \(brief([x])) want \(brief([w?.value ?? was])) trash \(brief([copy])) entry step \(e.step)")
                        }
                    }
                }
                continue
            case 24..<29:
                let theirs = try d.b.content(for: d.page).elements
                guard !theirs.isEmpty else { continue }
                if erases, Int.random(in: 0..<4, using: &rng) == 0 {
                    let p = pick(theirs); try d.b.apply(.remove(p.map(\.id)), to: d.page); log.append("B erase \(p.map { short($0.id) })")
                } else {
                    var p = pick(theirs).map(change)
                    if Int.random(in: 0..<4, using: &rng) == 0 {   // back to a value it had here before: B's all the same
                        try d.b.apply(.update(p), to: d.page); d.clockB.ms += 1; echoes += 1
                        p = p.map { e in (seen.randomElement(using: &rng)! + theirs).first { $0.id == e.id }! }
                    }
                    try d.b.apply(.update(p), to: d.page); log.append("B update \(p.map { short($0.id) }) \(brief(p))")
                }
                continue
            case 29..<32:
                let pre = try d.a.content(for: d.page)
                try d.toA()
                let post = try d.a.content(for: d.page)
                for (id, m) in post.sync!.meta {
                    guard let o = pre.sync!.meta[id], let v = states(post, ids: [id])[id]?.element else { continue }
                    for g in ElementGroup.allCases where o[g] != m[g] { won[id, default: [:]][g, default: []].append(Won(step: step, value: v)) }
                }
                log.append("B -> A: \(post.elements.map { short($0.id) })")
                seen.append(post.elements)
                continue
            case 32..<35:
                try d.toB(); log.append("A -> B"); continue
            default:
                guard relaunch, !unread else { continue }
                try d.a.save()
                if early { try await d.relaunch(load: false); unread = true; heldFwd = fwd; fwd = []; versionAtOpen = stackOps; log.append("A relaunch, undo.json unread"); continue }
                try await d.relaunch(); log.append("A relaunch \(d.a.undoStack.count)/\(d.a.redoStack.count)")
                if d.a.undoStack.count != back.count || d.a.redoStack.count != fwd.count { bad("relaunch stack", "\(d.a.undoStack.count) \(back.count)"); break steps }
                continue
            }
            guard d.a.undoStack.count > entries else { continue }
            back.append(Entry(before: now, after: try d.ink, step: step, whole: whole)); fwd = []; stackOps += 1
            seen.append(try d.ink)
        }
        if kinds.values.reduce(0, +) > before { runsBad += 1 }
    }
    let text = "[undo] \(label): \(seeds.count) runs, \(revived) elements brought back, \(remoteKept) groups with a remote value to keep, \(ordered) placed in draw order, \(echoes) echoed values, bad runs \(runsBad), \(kinds)\n" + sample.map { "  [\($0.key)] \($0.value)" }.joined(separator: "\n")
    print(text)
    #expect(runsBad == 0, "\(text)")
    #expect(revived > 0 && remoteKept > 0 && ordered > 0, "nothing was put back: the check is empty")
}

/// What the random check mixes in. Each row draws, erases, restores, undoes and relaunches on A, and edits on B.
private enum Mix: String, CaseIterable {
    case strokes, texts, remoteErases, remoteErasesTextsRelaunches, editsBeforeUndoIsRead, everything
}

/// Compares every element an undo or redo puts back with a plain model: group by group, the value it had before the
/// entry's edit, or what the other device wrote since. MARGIN_UNDO_RUNS=<n> runs n seeds per row (default 12);
/// MARGIN_UNDO_START moves the seeds.
@Test(arguments: Mix.allCases) @MainActor fileprivate func undoBesideAnotherDeviceMatchesTheModel(_ mix: Mix) async throws {
    let env = ProcessInfo.processInfo.environment
    let runs = UInt64(env["MARGIN_UNDO_RUNS"] ?? "") ?? 12
    let first = UInt64(env["MARGIN_UNDO_START"] ?? "") ?? UInt64(Mix.allCases.firstIndex(of: mix)! * 10_000)
    try await hunt(seeds: first..<(first + runs), steps: 120, erases: [.remoteErases, .remoteErasesTextsRelaunches, .everything].contains(mix),
                   texts: [.texts, .remoteErasesTextsRelaunches, .everything].contains(mix), relaunch: mix != .remoteErases,
                   early: [.editsBeforeUndoIsRead, .everything].contains(mix), label: mix.rawValue)
}
