import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: Randomized convergence

private enum Op: CaseIterable {
    case draw, strokeErase, pixelErase, lassoMove, recolour, typeText, undo, redo
    /// Edits what another device's next undo would take back, so undos meet work done elsewhere (ADR-017).
    case contest
    case pageAdd, pageRemove, pageMove, pageDuplicate, insertPDF
    /// "Rotate page" (ADR-028): a quarter turn either way or a half turn, one undo step, on a live page (plain or PDF).
    case rotate
    case rename, favourite, trash, restore
    case restoreVersion, restoreTrashedPage
    case pageTag, pageLink, deleteTag
    case recording, card
    case folder, smartFolder, tagEdit
    case scratchNew, scratchDraw, scratchRecolour, scratchCard, scratchPurge
    case save, send, fetch, relaunch, clockJump, horizon

    /// MARGIN_SYNC_MIX=undo: mostly edits, version restores and undos, so undo steps often go back past a restore.
    static let undoMix = ProcessInfo.processInfo.environment["MARGIN_SYNC_MIX"] == "undo"

    var weight: Int { Op.undoMix ? undoMixWeight : usualWeight }

    private var undoMixWeight: Int {
        switch self {
        case .undo: 30
        case .strokeErase, .lassoMove, .recolour, .restoreVersion: 15
        case .draw: 12
        case .redo, .pixelErase, .typeText: 6
        case .send, .fetch, .save: 4
        case .contest, .relaunch: 2
        default: 1
        }
    }

    private var usualWeight: Int {
        switch self {
        case .draw: 21
        case .strokeErase, .pixelErase, .lassoMove, .typeText, .undo: 6
        case .recolour: 5
        case .save: 4
        case .redo, .pageAdd, .pageRemove, .pageMove, .pageTag, .contest: 3
        case .rotate: 2
        case .pageDuplicate, .rename, .relaunch, .clockJump, .pageLink, .recording, .card, .folder, .scratchDraw, .scratchRecolour, .scratchCard: 2
        case .insertPDF, .favourite, .trash, .restore, .restoreVersion, .restoreTrashedPage, .deleteTag: 1
        case .smartFolder, .tagEdit, .scratchNew, .scratchPurge, .horizon: 1
        case .send, .fetch: 8
        }
    }

    /// Ops whose effect on ids the oracle reads by diffing before/after. Merges and relaunches are handled apart.
    var isLocalEdit: Bool { !Op.apart.contains(self) }
    /// Not diffed: sync and process ops, and the library and scratch-notebook ops (they never touch the shared
    /// notebook's element ids or page marks). Only these run on a device that doesn't have the shared notebook yet.
    static let apart: [Op] = [.save, .send, .fetch, .relaunch, .clockJump, .horizon, .folder, .smartFolder, .tagEdit,
                              .scratchNew, .scratchDraw, .scratchRecolour, .scratchCard, .scratchPurge]

    static func pick(_ rng: inout SplitMix64) -> Op {
        var roll = Int.random(in: 0..<allCases.reduce(0) { $0 + $1.weight }, using: &rng)
        for op in allCases {
            if roll < op.weight { return op }
            roll -= op.weight
        }
        return .draw
    }
}

/// One seeded run. The seed fixes the op sequence, but replica ids, chunk ids, new UUIDs and page-key jitter
/// are random, so the op log (written to a temp file and named in every failure) is the repro, not the seed alone.
@MainActor
private final class ConvergenceRun {
    let seed: UInt64
    /// Random stream (MARGIN_SYNC_STREAM): 0 is the default; another shifts the generator's start, while the seed still
    /// picks the replica count.
    let stream: UInt64
    /// Tombstone GC on every replica (MARGIN_SYNC_GC=1); off by default, like the app.
    let gc: Bool
    var rng: SplitMix64
    let cloud = FakeCloud()
    var reps: [SimReplica] = []
    var pristine: URL!
    var serverRoot: URL?
    var notebookID: UUID!
    let pdf = blankPDF(pages: 2)
    var log: [String] = []
    let logURL: URL

    // The oracle. Creator -1 = present from the start.
    var created: [UUID: Int] = [:]
    var createdPages: [UUID: Int] = [:]
    /// Ids that some replica took off a live page (erase, replace, undo of an add) at any point.
    var removed: Set<UUID> = []
    var failures: [String] = []

    /// Page tags and links (ADR-010): (page, tag id or link id) marks, read from every page state, live or trashed.
    struct Mark: Hashable { var page: UUID; var id: UUID }
    let tagPool = (0..<3).map { _ in UUID() }
    var marked: [Mark: Int] = [:]
    var unmarked: Set<Mark> = []
    var deletedTag: Set<Int> = []
    /// Pages each replica's own edit took off the live list. One every replica trashed itself gets no notice anywhere.
    var trashedHere: [UUID: Set<Int>] = [:]

    /// Library oracle (g): every folder, tag and smart folder made, and those some device deleted.
    var libraryMade: Set<UUID> = []
    var libraryDeleted: Set<UUID> = []
    /// Scratch notebooks (i): made here, drawn on and recoloured with one unique colour per write, given cards with
    /// unique fronts, at most one purged.
    var scratch: [UUID] = []
    /// Per scratch stroke: its notebook, and every colour written to it with the write's style stamp. The newest
    /// write is its colour wherever it converged.
    var scratchStrokes: [UUID: (notebook: UUID, writes: [(s: Stamp, colour: ColorRGBA)])] = [:]
    var scratchCards: [UUID: Set<String>] = [:]
    var purgedScratch: (id: UUID, seen: Set<ColorRGBA>, seenCards: Set<String>)?
    /// Tombstone GC (ADR-024): the horizon op ran; ids (elements, pages, library items) a GC or a stale prune dropped
    /// or moved to copies under new ids;
    /// for diagnostics, how a collected id may have come back (a local edit made it live, or another device held it
    /// in unsent work when it was dropped); collected ids live again at the end ((j) fails on each).
    var jumped = false, brokenOff = 0
    var collected: Set<UUID> = []
    var revived: [UUID: String] = [:]
    var collectedBy: [UUID: String] = [:]
    var backAgain: Set<UUID> = []
    var colourCount = 0
    /// After a contest: the contesting replica sends next, then the contested one fetches and undoes, so the undo
    /// meets the other device's edit. Ops queued per replica run before random ones.
    var forced: [Int: [Op]] = [:]
    var contested: [Int: Int] = [:]
    /// The op running now came from `forced`: its send or fetch is whole, not partial.
    var forcedNow = false

    /// Undo oracles (ADR-017). (j): element ids each replica's own edits changed (a page it removed or brought
    /// back counts as editing every id on it), the page fields it changed (title, paper, bookmark, each tag and
    /// link), every value it wrote per element, and every clock replica id it stamped with (a relaunch makes a new
    /// one). (k): a mirror of each replica's undo and redo stacks: per entry, the pages its edit changed (live or
    /// not, info, elements), the title and the page order, before and after; nil = unknown (a merge touched one of
    /// them, or the stacks were reloaded from an older file). (l) is checked right after each undo/redo.
    var editedHere: [Int: Set<UUID>] = [:]
    var editedFields: [Int: Set<String>] = [:]
    var wrote: [Int: [UUID: [CanvasElement]]] = [:]
    var ownReplicas: [Int: Set<UInt64>] = [:]
    struct PageView: Equatable { var live: Bool; var info: PageInfo; var elements: [CanvasElement] }
    struct UndoEntry {
        var pages: [UUID: (before: PageView?, after: PageView?)] = [:]
        var title: (before: String, after: String)?
        var order: (before: [UUID], after: [UUID])?
        var isEmpty: Bool { pages.isEmpty && title == nil && order == nil }
        var reversed: UndoEntry {
            UndoEntry(pages: pages.mapValues { (before: $0.after, after: $0.before) }, title: title.map { (before: $0.after, after: $0.before) },
                      order: order.map { (before: $0.after, after: $0.before) })
        }
    }
    var undoMirror: [Int: [UndoEntry?]] = [:], redoMirror: [Int: [UndoEntry?]] = [:]
    var lastUndo: UndoResult?
    var exactUndos = 0, skippedUndos = 0, keptChecked = 0

    /// A notebook's state as the undo oracles read it: every page known to sync (live and trashed).
    struct UndoState {
        var contents: [UUID: PageContent]
        var views: [UUID: PageView]
        var trs: [UUID: Stamp]
        var title: String
        var order: [UUID]
        var live: Set<UUID> { Set(order) }
    }

    /// Before an op, for the undo oracles.
    struct UndoSnap {
        var doc: NotebookDocument
        var state: UndoState
        var isMerge: Bool
        /// Counts every step made or taken (`NotebookDocument.undoVersion`).
        var undoVersion: UInt64
        /// undo/redo: the entry about to run.
        var top: UndoOp?
    }

    func nextColour() -> ColorRGBA {
        colourCount += 1
        return ColorRGBA(r: UInt8(colourCount & 255), g: UInt8(colourCount >> 8), b: 77)
    }

    func marks(_ doc: NotebookDocument) -> Set<Mark> {
        pageStates(doc.notebook).values.reduce(into: []) { out, s in
            for t in s.info.tagIDs { out.insert(Mark(page: s.info.id, id: t)) }
            for l in s.info.links { out.insert(Mark(page: s.info.id, id: l.id)) }
        }
    }

    init(seed: UInt64, stream: UInt64 = 0, gc: Bool = false) {
        self.seed = seed
        self.stream = stream
        self.gc = gc
        rng = SplitMix64(seed: seed &+ stream << 32)
        logURL = FileManager.default.temporaryDirectory.appending(path: "margin-sync-seed-\(seed)-stream-\(stream)\(gc ? "-gc" : "")-\(UUID().uuidString.prefix(8)).log")
    }

    var label: String { "seed \(seed), stream \(stream), GC \(gc ? "on" : "off"), op log \(logURL.path)" }

    func fail(_ message: String) { failures.append(message) }

    func run(replicas count: Int, opsEach: Int) async {
        do {
            try await body(count: count, opsEach: opsEach)
        } catch {
            fail("threw \(error) after \(log.count) ops")
        }
        try? (log + failures.map { "FAILED: \($0)" }).joined(separator: "\n").write(to: logURL, atomically: true, encoding: .utf8)
        for f in failures {
            Issue.record("\(label): \(f)\nlast ops:\n\(log.suffix(30).joined(separator: "\n"))")
        }
        for root in [pristine, serverRoot].compactMap({ $0 }) + reps.map(\.root) { try? FileManager.default.removeItem(at: root) }
    }

    private func body(count: Int, opsEach: Int) async throws {
        let clocks = (0..<count).map { _ in UInt64(Int64(epoch) + Int64.random(in: -3_600_000...3_600_000, using: &rng)) }
        // Replicas from r2 on start without the notebook and build it from records.
        (notebookID, reps, pristine) = try replicas(count, clocks: clocks, empty: Set(2..<count), gc: gc)
        // The devices that have the notebook share a library.json with three tags, all stamped zero (identical on
        // every device); the others get them through the Library zone.
        struct LibraryJSON: Encodable {
            var version = 3, folders: [Folder] = [], tags: [MarginCore.Tag], smartFolders: [SmartFolder] = [], sync: LibrarySyncMeta
        }
        let zero: [String: Stamp] = ["name": .zero, "color": .zero, "deleted": .zero]
        let library = try JSONEncoder().encode(LibraryJSON(tags: tagPool.enumerated().map { MarginCore.Tag(id: $1, name: "tag\($0)") },
                                                           sync: LibrarySyncMeta(tags: Dictionary(uniqueKeysWithValues: tagPool.map { ($0.uuidString, zero) }))))
        for r in reps where r.doc != nil {
            try library.write(to: r.root.appending(path: "library.json"))
            try r.relaunch(saving: true)
        }
        libraryMade.formUnion(tagPool)
        // A device's first start sends everything it has (`SyncCoordinator.start`), done here before any op. Two devices
        // holding the same records that no server ever had is not a real state (only this shared start makes one): a
        // stale prune on each would copy the same page (a known limit, ADR-024).
        for r in reps where r.doc != nil {
            r.store.sync.markPending(r.store.allSyncKeys())
            try r.store.sync.persist()
            var g = rng
            try await r.portSend(to: cloud, partial: false, rng: &g)
            rng = g
        }
        let start = try heldIDs(reps[0].doc)
        for id in start.all { created[id] = -1 }
        for id in start.pages { createdPages[id] = -1 }

        let began = ContinuousClock.now
        for step in 0..<opsEach {
            for r in reps.shuffled(using: &rng) {
                r.time.ms += UInt64.random(in: 1...40, using: &rng)
                forcedNow = forced[r.index]?.isEmpty == false
                // A contested replica only saves until the contest reaches it, so its next undo is the contested entry.
                let op = forcedNow ? forced[r.index]!.removeFirst() : contested.values.contains(r.index) ? .save : Op.pick(&rng)
                try await act(op, on: r, step: step)
            }
            if step % 100 == 99 { for r in reps where r.doc != nil { try checkInvariants(r.doc, "r\(r.index) step \(step), \(label)") } }
        }
        let edited = ContinuousClock.now - began

        guard try await quiesce() else { return }
        if jumped {
            // Every device past the horizon on one clock, so all agree on what is old; each collects, then the deletes go.
            let t = reps.map { max($0.time.ms, $0.store.sync.clock.last.millis) }.max()! + SyncGC.horizonMillis + 30 * 86_400_000
            for r in reps { r.time.ms = t }
            for r in reps { log.append("final r\(r.index) " + (try await collect(r))) }
            guard try await quiesce() else { return }
        }
        try checkServerHoldsEverything(reps[0])
        // A new device with nothing: the whole library comes from records alone.
        let serverRoot = syncRoot()
        self.serverRoot = serverRoot
        let server = try SimReplica(index: count, root: serverRoot, time: FakeTime(epoch), notebookID: notebookID, gc: gc)
        _ = try await fetch(server, partial: false)
        if !server.parked.isEmpty { fail("server device parked \(server.parked.count) records") }
        try checkLibraryAndScratch(reps + [server])

        let reference = try canonicalSnapshot(reps[0].doc)
        let noticed = reps.reduce(into: Set<UUID>()) { $0.formUnion($1.trashNotices) }
        for r in reps + [server] {
            let name = r === server ? "server" : "r\(r.index)"
            guard r.doc != nil else { fail("\(name) never built the notebook"); continue }
            try checkInvariants(r.doc, "\(name), \(label)")
            let held = try heldIDs(r.doc)
            let ids = Set(created.keys)
            if case let missing = ids.subtracting(held.all).subtracting(collected), !missing.isEmpty {
                fail("(a) \(name) lost created ids \(missing.map(short).sorted())")
            }
            if case let dead = ids.subtracting(removed).subtracting(held.live).subtracting(collected), !dead.isEmpty {
                fail("(b) \(name) has never-removed ids that are not live \(dead.map(short).sorted())")
            }
            // (d) A never-removed id off a live page is on a page some replica was told went to the trash.
            let live = Set(r.doc.notebook.pages.map(\.id))
            for page in r.doc.notebook.sync!.pages.keys where !live.contains(page) && !noticed.contains(page)
                && trashedHere[page]?.count != reps.count {
                let stranded = Set(try r.doc.content(for: page).elements.map(\.id)).intersection(ids).subtracting(removed)
                if !stranded.isEmpty { fail("(d) \(name): page \(short(page)) went to the trash without a notice, holding \(stranded.map(short).sorted())") }
            }
            if case let gone = Set(createdPages.keys).subtracting(held.pages).subtracting(collected), !gone.isEmpty {
                fail("(c) \(name) lost pages \(gone.map(short).sorted())")
            }
            if Set(r.doc.notebook.pages.map(\.id)).count != r.doc.notebook.pages.count { fail("(c) \(name) lists a page twice") }
            // (f) A tag or link some device added and no device ever took off is on every replica.
            if case let lost = Set(marked.keys).subtracting(unmarked).subtracting(marks(r.doc)).filter({ !collected.contains($0.page) }), !lost.isEmpty {
                fail("(f) \(name) lost tags/links \(lost.map { "\(short($0.page))/\(short($0.id))" }.sorted())")
            }
            // (j) Nothing a GC or a stale prune dropped is live again (ADR-024). `revived` only says how it came back.
            let back = collected.intersection(held.live.union(r.doc.notebook.pages.map(\.id)))
            backAgain.formUnion(back)
            if !back.isEmpty { fail("(j) \(name): collected ids are live again \(back.map { "\(short($0)) (\(collectedBy[$0] ?? ""); \(revived[$0] ?? "?"))" }.sorted())") }
            if try canonicalSnapshot(r.doc) != reference { fail("\(name) did not converge with r0") }
            try r.doc.save()
            try checkVersionsResolve(r.doc, "\(name) before relaunch")   // warm writer: memo and onDisk baseline
            // What converged in memory is what's on disk.
            try r.relaunch(saving: true)
            if try canonicalSnapshot(r.doc) != reference { fail("\(name) differs from r0 after relaunch") }
            try checkVersionsResolve(r.doc, name)
        }
        let n = reps[0].doc.notebook
        print("[sync] seed \(seed) stream \(stream) GC \(gc ? "on" : "off")\(Op.undoMix ? " undo mix" : ""): \(count) replicas x \(opsEach) ops in \(edited); \(cloud.head) saves, \(cloud.conflicts) conflicts, "
              + "\(cloud.entries.count) records; \(n.pages.count) live / \(n.sync!.trashedPages.count) trashed pages, "
              + "\(created.count) ids, \(removed.count) removed; \(marked.count) tags/links, \(unmarked.count) taken off; "
              + "library \(libraryMade.count) made / \(libraryDeleted.count) deleted; \(scratch.count) scratch, "
              + (purgedScratch.map { "purged one: saw \($0.seen.count) strokes, \($0.seenCards.count) cards, " } ?? "no purge, ")
              + "\(reps.reduce(0) { $0 + $1.recovered.count }) recovered copies; \(exactUndos) undos checked exact, "
              + "\(skippedUndos) with skips, \(keptChecked) kept versions checked; "
              + (jumped ? "GC dropped \(collected.count) ids, \(backAgain.count) revived, \(brokenOff) refetches broke off" : "no GC"))
    }

    /// One op on one device, with the oracles around it. `edit` does the op's work in place of its random choice.
    func act(_ op: Op, on r: SimReplica, step: Int, edit: (() throws -> String)? = nil) async throws {
        if op.isLocalEdit && r.doc == nil { log.append("\(step) r\(r.index) \(op) (no notebook yet)"); return }
        await r.doc?.loadUndo()   // the stacks are read in the background: settle them so runs repeat
        let before = op.isLocalEdit ? try heldIDs(r.doc) : nil
        let marksBefore = op.isLocalEdit ? marks(r.doc) : []
        let livePagesBefore = op.isLocalEdit ? Set(r.doc.notebook.pages.map(\.id)) : []
        let snap = try undoSnap(op, r)
        ownReplicas[r.index, default: []].insert(r.store.sync.clock.replica)
        log.append("\(step) r\(r.index) \(op)")
        let detail: String
        if let edit { detail = try edit() } else { detail = try await perform(op, on: r) }
        log[log.count - 1] += detail.isEmpty ? "" : " \(detail)"
        ownReplicas[r.index, default: []].insert(r.store.sync.clock.replica)
        if op == .send, let o = contested.removeValue(forKey: r.index) { forced[o, default: []] += [.fetch, .undo] }
        await r.doc?.loadUndo()
        try undoOracle(op, r, snap, saving: detail == "after save")
        if let before {
            let after = try heldIDs(r.doc)
            for id in after.all.subtracting(before.all) { created[id] = r.index }
            for id in after.pages.subtracting(before.pages) { createdPages[id] = r.index }
            removed.formUnion(before.live.subtracting(after.live))
            for id in after.live.subtracting(before.live).intersection(collected) { revived[id] = "\(step) r\(r.index) \(op)" }
            for id in Set(r.doc.notebook.pages.map(\.id)).subtracting(livePagesBefore).intersection(collected) { revived[id] = "\(step) r\(r.index) \(op) page" }
            let marksAfter = marks(r.doc)
            for m in marksAfter.subtracting(marksBefore) { marked[m] = r.index }
            unmarked.formUnion(marksBefore.subtracting(marksAfter))
            for p in livePagesBefore.subtracting(r.doc.notebook.pages.map(\.id)) { trashedHere[p, default: []].insert(r.index) }
        }
    }

    private func undoState(_ doc: NotebookDocument) throws -> UndoState {
        var contents: [UUID: PageContent] = [:], views: [UUID: PageView] = [:], trs: [UUID: Stamp] = [:]
        let live = Set(doc.notebook.pages.map(\.id))
        for (p, state) in pageStates(doc.notebook) {
            let c = try doc.content(for: p)
            var info = state.info
            info.modifiedAt = .distantPast   // local only
            info.links.sort { UUID.precedes($0.id, $1.id) }   // undo writes links in id order
            contents[p] = c
            views[p] = PageView(live: live.contains(p), info: info, elements: c.elements)
            trs[p] = state.meta.trs
        }
        return UndoState(contents: contents, views: views, trs: trs, title: doc.notebook.title, order: doc.notebook.pages.map(\.id))
    }

    private func undoSnap(_ op: Op, _ r: SimReplica) throws -> UndoSnap? {
        guard let doc = r.doc else { return nil }
        let merges = op == .send || op == .fetch || op == .relaunch
        guard op.isLocalEdit || merges else { return nil }
        return UndoSnap(doc: doc, state: try undoState(doc), isMerge: merges,
                        undoVersion: doc.undoVersion,
                        top: op == .undo ? doc.undoStack.last : op == .redo ? doc.redoStack.last : nil)
    }

    /// A page trashed and a page that isn't there yet look the same to an undo (undoing an add trashes the page).
    private func same(_ a: PageView?, _ b: PageView?) -> Bool { a == b || (a == nil && b?.live == false) || (b == nil && a?.live == false) }

    /// How a page differs from the one an undo should have given back.
    private func difference(_ got: PageView?, want: PageView?) -> String {
        guard let got, let want else { return got == nil ? "page missing" : "page should not be there" }
        var out: [String] = []
        if got.live != want.live { out.append(got.live ? "live, should be trashed" : "trashed, should be live") }
        if got.info != want.info { out.append("info \(got.info), should be \(want.info)") }
        let (g, w) = (Dictionary(got.elements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                      Dictionary(want.elements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
        for e in want.elements where g[e.id] == nil { out.append("\(short(e.id)) missing") }
        for e in got.elements where w[e.id] == nil { out.append("\(short(e.id)) should not be there") }
        for e in want.elements {
            guard let x = g[e.id], x != e else { continue }
            out.append("\(short(e.id)) has another \(ElementGroup.allCases.filter { x.differs($0, from: e) })")
        }
        if case let (x, y) = (got.elements.map(\.id).filter { w[$0] != nil }, want.elements.map(\.id).filter { g[$0] != nil }), x != y {
            out.append("draw order \(x.map(short)), should be \(y.map(short))")
        }
        return out.joined(separator: "; ")
    }

    /// The last ops that can matter for a page on one replica: those naming the page, and its undos, redos, fetches
    /// and relaunches.
    private func story(of page: UUID, _ replica: Int) -> String {
        log.filter { l in
            l.contains(" r\(replica) ") && (l.contains(short(page)) || [" undo", " redo", " fetch", " relaunch"].contains { l.contains($0) })
        }.suffix(25).joined(separator: "\n")
    }

    /// Each page field an edit changed, as "page.field" keys: paper, bookmark, every tag and link id.
    private func fieldsChanged(_ a: UndoState, _ b: UndoState) -> Set<String> {
        var out: Set<String> = a.title == b.title ? [] : ["title"]
        for (p, x) in a.views {
            guard let y = b.views[p] else { continue }
            if x.info.paper != y.info.paper { out.insert("\(p).paper") }
            if x.info.bookmark != y.info.bookmark { out.insert("\(p).bookmark") }
            // Size and PDF turn: one register (ADR-028), so one field.
            if x.info.size != y.info.size || x.info.pdfBacking?.rotation != y.info.pdfBacking?.rotation { out.insert("\(p).shape") }
            for t in x.info.tagIDs.symmetricDifference(y.info.tagIDs) { out.insert("\(p).tag.\(t)") }
            let (lx, ly) = (Dictionary(x.info.links.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                            Dictionary(y.info.links.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
            for l in Set(lx.keys).union(ly.keys) where lx[l] != ly[l] { out.insert("\(p).link.\(l)") }
        }
        return out
    }

    /// (j) An undo or redo changes only what this replica edited: element ids, page fields, and per element only the
    ///     sync groups whose newest write is its own (or still holds a value it wrote). It trashes or brings back
    ///     only pages whose last trash or restore was its own, and never trashes a page holding others' ids.
    /// (k) When no merge touched an entry's pages, title or order since its edit and they are as the edit left them,
    ///     undo gives back exactly the state before it (and redo the state after), across relaunches that saved.
    /// (l) Every element part an undo skipped on a page with history is kept: an undoSkipped version that reads back
    ///     whole and holds the page as the undo asked for it.
    private func undoOracle(_ op: Op, _ r: SimReplica, _ s: UndoSnap?, saving: Bool) throws {
        let i = r.index
        var u = undoMirror[i] ?? [], rd = redoMirror[i] ?? []
        defer {
            // Anything that doesn't line up with the real stacks becomes unknown.
            if let doc = r.doc {
                if u.count != doc.undoStack.count { u = Array(repeating: nil, count: doc.undoStack.count) }
                if rd.count != doc.redoStack.count { rd = Array(repeating: nil, count: doc.redoStack.count) }
            }
            (undoMirror[i], redoMirror[i]) = (u, rd)
        }
        guard let doc = r.doc, let s else { return }
        let reopened = s.doc !== doc
        if reopened && !(op == .relaunch && saving) { (u, rd) = ([], []); return }
        let a = try undoState(doc), b = s.state

        if s.isMerge {   // entries on pages, the title or the order a merge touched become unknown
            var touched = b.live.symmetricDifference(a.live)
            for p in Set(a.views.keys).union(b.views.keys)
            where a.contents[p] != b.contents[p] || a.views[p] != b.views[p] || a.trs[p] != b.trs[p] { touched.insert(p) }
            let (title, order) = (a.title != b.title, a.order != b.order)
            func clean(_ e: UndoEntry?) -> UndoEntry? {
                e.flatMap { Set($0.pages.keys).isDisjoint(with: touched) && !(title && $0.title != nil) && !(order && $0.order != nil) ? $0 : nil }
            }
            (u, rd) = (u.map(clean), rd.map(clean))
            return
        }
        guard !reopened else { return }
        func values(_ st: UndoState) -> [UUID: CanvasElement] {
            st.contents.values.reduce(into: [:]) { out, c in for e in c.elements { out[e.id] = e } }
        }
        let (vb, va) = (values(b), values(a))
        let changed = Set(vb.keys).union(va.keys).filter { vb[$0] != va[$0] }
        let flipped = b.live.symmetricDifference(a.live)
        let onFlipped = flipped.reduce(into: Set<UUID>()) { out, p in
            for e in (b.views[p]?.elements ?? []) + (a.views[p]?.elements ?? []) { out.insert(e.id) }
        }
        let fields = fieldsChanged(b, a)
        var entry = UndoEntry()
        for p in Set(b.views.keys).union(a.views.keys) where b.views[p] != a.views[p] { entry.pages[p] = (b.views[p], a.views[p]) }
        if b.title != a.title { entry.title = (b.title, a.title) }
        if b.order != a.order { entry.order = (b.order, a.order) }

        if op == .undo || op == .redo {
            let mine = editedHere[i, default: []], own = ownReplicas[i, default: []]
            if case let foreign = changed.subtracting(mine), !foreign.isEmpty {
                fail("(j) r\(i) \(op) changed ids it never edited \(foreign.map(short).sorted())")
            }
            for p in b.live.subtracting(a.live) {
                if case let foreign = Set((a.views[p]?.elements ?? []).map(\.id)).subtracting(mine), !foreign.isEmpty {
                    fail("(j) r\(i) \(op) trashed page \(short(p)) holding ids it never edited \(foreign.map(short).sorted())")
                }
            }
            for p in flipped where !(b.trs[p].map { own.contains($0.replica) } ?? true) {
                fail("(j) r\(i) \(op) \(a.live.contains(p) ? "brought back" : "trashed") page \(short(p)), last trashed or restored elsewhere")
            }
            // Fields on pages live before and after (a page coming or going is checked by its trash stamp above).
            let liveBoth = b.live.intersection(a.live)
            let foreignFields = fields.filter { f in f == "title" || liveBoth.contains { f.hasPrefix("\($0).") } }
                .subtracting(editedFields[i, default: []])
            if !foreignFields.isEmpty { fail("(j) r\(i) \(op) changed fields it never edited \(foreignFields.sorted())") }
            // Per sync group (ADR-008): an element edited in place changes only groups this replica wrote last,
            // or that still hold a value it wrote (another device wrote the same value since).
            let metaOf = b.contents.values.reduce(into: [UUID: ElementMeta]()) { out, c in
                for (id, m) in c.sync?.meta ?? [:] { out[id] = m }
            }
            for id in changed {
                guard let x = vb[id], let y = va[id], let m = metaOf[id] else { continue }
                for g in ElementGroup.allCases where x.differs(g, from: y) {
                    let stamp = g == .geometry ? m.gs : g == .style ? m.ss : m.ts
                    let held = wrote[i]?[id]?.contains { !x.differs(g, from: $0) } ?? false
                    if !own.contains(stamp.replica) && !held {
                        fail("(j) r\(i) \(op) changed \(g) of \(short(id)), last written elsewhere")
                    }
                }
            }
            if let result = lastUndo {
                var from = op == .undo ? u : rd, to = op == .undo ? rd : u
                var exact: UndoEntry?
                if let e = from.popLast() ?? nil, !e.isEmpty, e.pages.allSatisfy({ same(b.views[$0.key], $0.value.after) }),
                   e.title.map({ $0.after == b.title }) ?? true, e.order.map({ $0.after == b.order }) ?? true {
                    exactUndos += 1
                    let wrongPages = e.pages.filter { !same(a.views[$0.key], $0.value.before) }
                    var wrong = wrongPages.keys.map(short).sorted()
                    if let t = e.title, t.before != a.title { wrong.append("title") }
                    if let o = e.order, o.before != a.order { wrong.append("order") }
                    if wrong.isEmpty { exact = e.reversed }
                    else {
                        let details = wrongPages.map { "\n\(short($0.key)): " + difference(a.views[$0.key], want: $0.value.before) + "\n" + story(of: $0.key, i) }
                        fail("(k) r\(i) \(op) did not give back \(wrong) (skipped \(result.skipped))" + details.joined())
                    }
                }
                let grew = (op == .undo ? doc.redoStack.count : doc.undoStack.count) > to.count
                if grew { to.append(exact) }
                (u, rd) = op == .undo ? (from, to) : (to, from)
                if result.skipped > 0 { skippedUndos += 1 }
                for p in doc.lastSkippedPages where doc.writer.canPin(p, package: doc.packageURL, now: doc.now())
                    && !doc.lastSkipCaptures.contains(where: { $0.page == p }) {
                    fail("(l) r\(i): skipped parts on \(short(p)) were not kept")
                }
                if !doc.lastSkipCaptures.isEmpty {
                    try doc.save()
                    for c in doc.lastSkipCaptures {
                        guard let v = doc.writer.records(c.page, package: doc.packageURL).first(where: { $0.id == c.id }), v.reason == .undoSkipped else {
                            fail("(l) r\(i): skipped parts on \(short(c.page)) were not kept"); continue
                        }
                        let content = try doc.writer.versionContent(c.page, id: c.id, package: doc.packageURL)
                        if content.missing > 0 { fail("(l) r\(i): undoSkipped version of \(short(c.page)) misses \(content.missing) values") }
                        // The page as the undo asked for it: every part forced onto the page as it was before.
                        let parts = elementParts(s.top, c.page)
                        if parts.count == 1, let pre = b.contents[c.page] {
                            let remote = pre.remoteWrites(toErased: parts[0].insert.map(\.element.id), ours: doc.isOurs)
                            let want = NotebookDocument.target(pre.elements, parts[0], remote: remote, force: true).elements
                            keptChecked += 1
                            if content.elements != want { fail("(l) r\(i): undoSkipped version of \(short(c.page)) is not the page the undo asked for") }
                        }
                    }
                }
            }
        } else if case let made = Int(doc.undoVersion - s.undoVersion), made > 0 {
            // Counted, not read off the stack's length, which stays the same once the stack is full. An op that made
            // several steps (a contest that trashes and restores a page) only shows what they did together: unknown.
            u += made == 1 ? [entry] : Array(repeating: nil, count: made)
            if u.count > doc.undoStack.count { u.removeFirst(u.count - doc.undoStack.count) }
            rd = []   // a new step empties the redo stack
        }
        editedHere[i, default: []].formUnion(changed.union(onFlipped))
        editedFields[i, default: []].formUnion(fields)
        for id in changed { if let v = va[id] { wrote[i, default: [:]][id, default: []].append(v) } }
    }

    private func firstPagePart(_ op: UndoOp?) -> UUID? {
        switch op {
        case .insertPage(let info, _, _, _, _)?: info.id
        case .removePage(let p, _, _)?: p
        case .batch(let ops)?: ops.lazy.compactMap { self.firstPagePart($0) }.first
        default: nil
        }
    }

    private func firstElementsPart(_ op: UndoOp?) -> (UUID, IDDiff)? {
        switch op {
        case .elements(let p, let d)?: (p, d)
        case .batch(let ops)?: ops.lazy.compactMap { self.firstElementsPart($0) }.first
        default: nil
        }
    }

    private func elementParts(_ op: UndoOp?, _ page: UUID) -> [IDDiff] {
        switch op {
        case .elements(let p, let d)?: p == page ? [d] : []
        case .batch(let ops)?: ops.flatMap { elementParts($0, page) }
        default: []
        }
    }

    /// (e) Every version any page keeps reads back whole (invariant R holds across merges, GC and relaunches).
    private func checkVersionsResolve(_ doc: NotebookDocument, _ name: String) throws {
        for p in doc.notebook.sync!.pages.keys {
            for v in doc.writer.records(p, package: doc.packageURL) {
                let c = try doc.writer.versionContent(p, id: v.id, package: doc.packageURL)
                if c.missing > 0 { fail("(e) \(name): \(v.reason) version \(short(v.id)) of \(short(p)) misses \(c.missing) values") }
            }
        }
    }

    /// Every record a converged replica would build is on the server with the same value: no state lives only
    /// on devices. Page modifiedAt is local-only, and an asset's URL is the sender's path, so neither is compared.
    private func checkServerHoldsEverything(_ r: SimReplica) throws {
        func normalized(_ v: RecordValue) -> RecordValue {
            switch v {
            case .page(var s): s.info.modifiedAt = .distantPast; return .page(s)
            case .asset(let sha, _): return .asset(sha: sha, URL(filePath: "/"))
            default: return v
            }
        }
        let keys = r.store.allSyncKeys()
        if keys != Set(cloud.entries.keys) {
            fail("server keys differ: \(keys.subtracting(cloud.entries.keys).count) only on r\(r.index), "
                 + "\(Set(cloud.entries.keys).subtracting(keys).count) only on the server "
                 + "\(Set(cloud.entries.keys).symmetricDifference(keys).map { "\($0.kind) \($0.name.prefix(13))" }.sorted().prefix(6))")
        }
        for (key, record) in r.store.outgoingRecords(for: keys) {
            guard let record, let server = cloud.entries[key]?.record else { continue }
            let mine = normalized(try RecordCodec.decode(record)), theirs = normalized(try RecordCodec.decode(server))
            guard mine != theirs else { continue }
            var detail = ""
            if case .inkChunk(_, let a) = mine, case .inkChunk(_, let b) = theirs {
                let x = Dictionary(a.map { ($0.element.id, $0) }, uniquingKeysWith: { p, _ in p })
                let y = Dictionary(b.map { ($0.element.id, $0) }, uniquingKeysWith: { p, _ in p })
                detail = ": only here \(Set(x.keys).subtracting(y.keys).map(short).sorted()), only on the server "
                    + "\(Set(y.keys).subtracting(x.keys).map(short).sorted()), different \(x.keys.filter { y[$0] != nil && y[$0] != x[$0] }.map(short).sorted())"
            }
            fail("server value differs for \(key.kind) \(key.name)\(detail)")
        }
    }

    private func folderOp(_ r: SimReplica) throws -> String {
        let live = r.store.folders
        switch Int.random(in: 0..<6, using: &rng) {
        case 0, 1:
            let parent = Bool.random(using: &rng) ? live.randomElement(using: &rng)?.id : nil
            let made = try r.store.createFolder(name: "f r\(r.index)", parent: parent)
            libraryMade.insert(made.id)
            return "create \(short(made.id)) in \(parent.map(short) ?? "top")"
        case 2:
            guard let f = live.randomElement(using: &rng) else { return "no folder" }
            try r.store.renameFolder(f.id, to: "f r\(r.index) \(log.count)")
            return "rename \(short(f.id))"
        case 3:
            // Concurrent moves can make a cycle across devices; the merged library shows those at the top level.
            guard let f = live.randomElement(using: &rng) else { return "no folder" }
            let into = Bool.random(using: &rng) ? live.randomElement(using: &rng)?.id : nil
            do { try r.store.moveFolder(f.id, into: into) } catch StorageError.folderCycle { return "cycle refused" }
            return "move \(short(f.id)) into \(into.map(short) ?? "top")"
        case 4:
            guard let f = live.randomElement(using: &rng) else { return "no folder" }
            let before = Set(r.store.folders.map(\.id))
            try r.store.deleteFolder(f.id)
            libraryDeleted.formUnion(before.subtracting(r.store.folders.map(\.id)))
            return "delete \(short(f.id))"
        default:
            guard r.store.notebooks.contains(where: { $0.id == notebookID }) else { return "no notebook" }
            let into = Set(live.filter { _ in Bool.random(using: &rng) }.map(\.id))
            try r.store.moveNotebook(notebookID, toFolders: into)
            return "notebook into \(into.map(short).sorted())"
        }
    }

    /// Stroke colours of a notebook here, every page.
    private func colours(of id: UUID, in store: LibraryStore) throws -> Set<ColorRGBA> {
        let d = try store.openNotebook(id, touch: false)
        var out: Set<ColorRGBA> = []
        for p in d.notebook.sync?.pages.keys ?? [UUID: PageMeta]().keys {
            for case .stroke(let s) in try d.loadContent(p, allowUnlisted: true).elements { out.insert(s.color) }
        }
        return out
    }

    /// (g) Every device ends with the same library; nothing made is missing, nothing never deleted is dead.
    /// (h) Every device holds the same notebooks with the same content.
    /// (i) A purge keeps, in a live notebook on every device, every stroke colour (the newest write) and every card
    ///     its purger never saw; the purged id is gone everywhere.
    private func checkLibraryAndScratch(_ all: [SimReplica]) throws {
        /// One canonical JSON line per item, by id.
        func library(_ s: LibraryStore) throws -> [String] {
            let e = JSONEncoder()
            e.outputFormatting = .sortedKeys
            let f = try s.allFolders.map { try e.encode(LibraryItemState(item: $0, stamps: s.stamps($0))) }
            let t = try s.allTags.map { try e.encode(LibraryItemState(item: $0, stamps: s.stamps($0))) }
            let m = try s.allSmartFolders.map { try e.encode(LibraryItemState(item: $0, stamps: s.stamps($0))) }
            return (f + t + m).map { String(decoding: $0, as: UTF8.self) }.sorted()
        }
        let reference = try library(all[0].store)
        let refNotebooks = Set((all[0].store.notebooks + all[0].store.trashedNotebooks).map(\.id))
        for r in all {
            let name = r === all.last ? "server" : "r\(r.index)"
            let s = r.store
            if case let mine = try library(s), mine != reference {
                fail("(g) \(name) library differs from r0: \(Set(mine).subtracting(reference).sorted().prefix(2)) vs "
                     + "\(Set(reference).subtracting(mine).sorted().prefix(2))")
            }
            let held = Set(s.allFolders.map(\.id) + s.allTags.map(\.id) + s.allSmartFolders.map(\.id))
            let live = Set(s.folders.map(\.id) + s.tags.map(\.id) + s.smartFolders.map(\.id))
            if case let missing = libraryMade.subtracting(held).subtracting(collected), !missing.isEmpty { fail("(g) \(name) lost library items \(missing.map(short).sorted())") }
            if case let dead = libraryMade.subtracting(libraryDeleted).subtracting(live), !dead.isEmpty {
                fail("(g) \(name) has never-deleted library items that are dead \(dead.map(short).sorted())")
            }
            let ids = Set((s.notebooks + s.trashedNotebooks).map(\.id))
            if ids != refNotebooks { fail("(h) \(name) holds notebooks \(ids.map(short).sorted()), r0 \(refNotebooks.map(short).sorted())") }
            for id in ids.intersection(refNotebooks) where id != notebookID {
                let a = try canonicalSnapshot(all[0].store.openNotebook(id, touch: false))
                if try canonicalSnapshot(s.openNotebook(id, touch: false)) != a { fail("(h) \(name) notebook \(short(id)) differs from r0") }
            }
            guard let purged = purgedScratch else { continue }
            if ids.contains(purged.id) || FileManager.default.fileExists(atPath: Layout.package(r.root, purged.id).path) {
                fail("(i) \(name) still has purged \(short(purged.id))")
            }
            if s.purged[purged.id] == nil, !collected.contains(purged.id) { fail("(i) \(name) has no tombstone for \(short(purged.id))") }
            var kept: Set<ColorRGBA> = [], keptCards: Set<String> = []
            for id in s.notebooks.map(\.id) {
                kept.formUnion(try colours(of: id, in: s))
                keptCards.formUnion(try s.cards(in: id).filter { $0.deletedAt == nil }.map(\.card.front))
            }
            let final = scratchStrokes.values.filter { $0.notebook == purged.id }.compactMap { $0.writes.max { $0.s < $1.s }?.colour }
            if case let lost = Set(final).subtracting(purged.seen).subtracting(kept), !lost.isEmpty {
                let strokes = scratchStrokes.filter { $0.value.notebook == purged.id && $0.value.writes.max { $0.s < $1.s }.map { lost.contains($0.colour) } == true }
                fail("(i) \(name) lost \(lost.count) stroke colours the purger never saw, on \(strokes.keys.map(short).sorted())"
                     + (collected.isDisjoint(with: strokes.keys) ? "" : " (some collected or pruned)"))
            }
            if case let lost = (scratchCards[purged.id] ?? []).subtracting(purged.seenCards).subtracting(keptCards), !lost.isEmpty {
                fail("(i) \(name) lost \(lost.count) cards the purger never saw")
            }
        }
    }

    // The rng can't go inout across an await (it is main-actor state): a local copy goes and comes back.
    /// Of `ids` one device dropped: those another device holds in a record it hasn't sent yet. That work was never
    /// seen by the dropper and may come back (newer ink revives a trashed page), so (j) allows it.
    private func unsentElsewhere(_ ids: Set<UUID>, from r: SimReplica) throws -> [UUID: String] {
        var out: [UUID: String] = [:]
        for x in reps where x !== r {
            let keys = x.store.sync.outstanding
            for id in keys.compactMap({ UUID(uuidString: $0.name) }).filter(ids.contains) { out[id] = "unsent on r\(x.index) when r\(r.index) dropped it" }   // pages, library items
            guard let doc = x.doc else { continue }
            for k in keys where k.kind == .inkChunk && k.notebookID == notebookID {
                guard let parts = k.chunkParts, let c = try? doc.peekContent(parts.page) else { continue }
                for (id, m) in c.sync?.meta ?? [:] where m.chunk == parts.chunk && ids.contains(id) {
                    out[id] = "unsent chunk on r\(x.index) when r\(r.index) dropped it (rs \(m.rs), synced \(x.store.sync.fetchMark?.synced ?? .zero))"
                }
            }
        }
        return out
    }

    /// Tombstone GC on one device (refetching first if stale).
    private func collect(_ r: SimReplica) async throws -> String {
        try await refetchIfStale(r)
        let g = try r.store.collectTombstones()
        try r.openDoc()
        revived.merge(try unsentElsewhere(g.ids.subtracting(g.copied), from: r)) { a, _ in a }
        noteCollected(g, by: "gc r\(r.index)")
        return "collected \(g.pages) pages, \(g.chunks) chunks, \(g.libraryItems) library items, \(g.purges) purges"
    }

    /// A stale device refetches and prunes before it sends or fetches (ADR-024), like the adapter.
    private func refetchIfStale(_ r: SimReplica) async throws {
        // Sometimes the refetch first breaks off on a zone error (empty or partial): it must prune nothing.
        if r.store.sync.isStale, Int.random(in: 0..<3, using: &rng) == 0 {
            let n = Int.random(in: 0...cloud.changes(after: 0).count, using: &rng)
            _ = try await r.refetchIfStale(from: cloud, brokenOff: n)
            log.append("   r\(r.index) stale: refetch broke off after \(n) records")
            brokenOff += 1
        }
        guard let report = try await r.refetchIfStale(from: cloud) else { return }
        log.append("   r\(r.index) stale: refetched, pruned \(report.pages) pages, \(report.chunks) chunks, "
                   + "\(report.libraryItems) library items, \(report.purges) notebooks")
        // Copied ids live on under new ones (rule (b)): not lost, but never live again under their own ids either.
        // Only the dropped ones can be held unsent elsewhere.
        revived.merge(try unsentElsewhere(report.ids.subtracting(report.copied), from: r)) { a, _ in a }
        noteCollected(report, by: "prune r\(r.index)")
        try await collectIfDue(r)
    }

    private func noteCollected(_ g: GCReport, by who: String) {
        collected.formUnion(g.ids)
        for id in g.ids where collectedBy[id] == nil { collectedBy[id] = "\(g.copied.contains(id) ? "copied" : "dropped") by \(who) at \(log.count)" }
    }

    /// The adapter's GC: after a complete fetch with nothing held, at most daily. The run's clocks move seconds, not
    /// days, so here it runs after every complete fetch: before the horizon op it only starts tombstones' clocks
    /// (`SyncTracker.deadSince`), after it, it collects what was dead back then.
    private func collectIfDue(_ r: SimReplica) async throws {
        guard reps.contains(where: { $0 === r }), r.parked.isEmpty, r.cursor == cloud.head else { return }
        let report = try await collect(r)
        if jumped { log.append("   r\(r.index) gc " + report) }
    }

    private func send(_ r: SimReplica, partial: Bool) async throws {
        try await refetchIfStale(r)
        var g = rng
        try await r.portSend(to: cloud, partial: partial, rng: &g)
        rng = g
        if case let pages = r.lastDeletes.filter({ $0.kind == .page }), !pages.isEmpty {
            log.append("   r\(r.index) deleted page records \(pages.map { String($0.name.prefix(8)) }.sorted())")
        }
        // Who sends a page record for a page some device collected: names the reviver in (j).
        for k in r.lastSaved where k.kind == .page {
            guard let p = UUID(uuidString: k.name), collected.contains(p) else { continue }
            let m = r.doc?.notebook.sync?.pages[p]
            log.append("   r\(r.index) sent collected page \(short(p)): trs \(m.map { "\($0.trs)" } ?? "-"), content \(m.map { "\($0.content)" } ?? "-"), trashed \(m?.trashedAt != nil)")
        }
    }

    /// Returns the slice size it merged with.
    private func fetch(_ r: SimReplica, partial: Bool) async throws -> Int {
        try await refetchIfStale(r)
        let slice = Int.random(in: 1...8, using: &rng)
        var g = rng
        try await r.portFetch(from: cloud, partial: partial, sliceSize: slice, rng: &g)
        rng = g
        try await collectIfDue(r)
        return slice
    }

    /// Everyone sends everything, then fetches everything, until nothing is pending and every cursor is at the head.
    private func quiesce() async throws -> Bool {
        for _ in 0..<25 {
            for r in reps { try await send(r, partial: false) }
            for r in reps { _ = try await fetch(r, partial: false) }
            if reps.allSatisfy({ $0.store.sync.pending.isEmpty && $0.store.sync.pendingDeletes.isEmpty && $0.parked.isEmpty
                                 && $0.cursor == cloud.head }) { return true }
        }
        var stuck: [String] = []
        for r in reps {
            // Why each parked record is still held: offer them once more and read the reasons.
            let held = await r.store.applyIncoming(r.parked.values.map(\.record)).held
            stuck.append("r\(r.index): " + r.store.sync.pending.map { "\($0.kind) \($0.name.prefix(13))" }.sorted().joined(separator: ", ")
                + " deletes " + r.store.sync.pendingDeletes.map { "\($0.kind) \($0.name.prefix(13))" }.sorted().joined(separator: ", ")
                + " parked " + r.parked.keys.map { "\($0.kind) \($0.zone.prefix(8))/\($0.name.prefix(13)): \(held[$0] ?? "merges now")" }.sorted().joined(separator: ", "))
        }
        fail("did not quiesce in 25 rounds; pending \(stuck), cursors \(reps.map(\.cursor)) of \(cloud.head)")
        return false
    }

    private func page(_ r: SimReplica) -> UUID? {
        let pages = r.doc.notebook.pages
        guard !pages.isEmpty else { return nil }
        // Most edits land on the first few pages, so replicas collide on the same elements.
        return Int.random(in: 0..<10, using: &rng) < 7 ? pages[Int.random(in: 0..<min(4, pages.count), using: &rng)].id
                                                        : pages.randomElement(using: &rng)!.id
    }

    private func pick(_ elements: [CanvasElement], upTo n: Int) -> [CanvasElement] {
        Array(elements.shuffled(using: &rng).prefix(Int.random(in: 1...n, using: &rng)))
    }

    private func perform(_ op: Op, on r: SimReplica) async throws -> String {
        let doc: NotebookDocument! = r.doc, id = r.notebookID   // nil only for the ops in `Op.apart`
        let pageCount = doc?.notebook.pages.count ?? 0
        switch op {
        case .draw, .strokeErase, .pixelErase, .lassoMove, .recolour, .typeText:
            guard let p = page(r) else { try doc.addPage(); return "(no live page: added one)" }
            let elements = try doc.content(for: p).elements
            let strokes = elements.filter { if case .stroke = $0 { true } else { false } }
            let edit: NotebookDocument.PageEdit
            switch op {
            case .draw:
                edit = .add((0..<Int.random(in: 1...3, using: &rng)).map { _ in
                    inkStroke(Float(Int.random(in: 0...400, using: &rng)), points: Int.random(in: 2...8, using: &rng))
                })
            case .strokeErase:
                guard !elements.isEmpty else { return "nothing on \(short(p))" }
                edit = .remove(pick(elements, upTo: 2).map(\.id))
            case .pixelErase:
                guard case .stroke(let s)? = strokes.randomElement(using: &rng) else { return "no stroke on \(short(p))" }
                let cut = max(1, s.points.count / 2)
                let pieces = [Array(s.points.prefix(cut)), Array(s.points.dropFirst(cut))].filter { !$0.isEmpty }
                edit = .replace(remove: [s.id], add: pieces.map { .stroke(Stroke(tool: s.tool, color: s.color, width: s.width, points: $0)) })
            case .lassoMove:
                guard !elements.isEmpty else { return "nothing on \(short(p))" }
                let d = Float(Int.random(in: 1...20, using: &rng))
                edit = .update(pick(elements, upTo: 3).compactMap { e -> CanvasElement? in
                    switch e {
                    case .stroke(var s): s.points = s.points.map { var q = $0; q.x += d; q.y -= d; return q }; return .stroke(s)
                    case .text(var t): t.frame = t.frame.offsetBy(dx: CGFloat(d), dy: CGFloat(-d)); return .text(t)
                    case .image: return nil
                    }
                })
            case .recolour:
                guard !strokes.isEmpty else { return "no stroke on \(short(p))" }
                let color = ColorRGBA(r: UInt8.random(in: 0...255, using: &rng), g: UInt8.random(in: 0...255, using: &rng), b: 0)
                edit = .update(pick(strokes, upTo: 3).map { e in
                    guard case .stroke(var s) = e else { return e }
                    s.color = color
                    return .stroke(s)
                })
            default:
                let texts = elements.filter(\.isText)
                if case .text(var t)? = texts.randomElement(using: &rng), Bool.random(using: &rng) {
                    t.text += "r\(r.index)"
                    edit = .update([.text(t)])
                } else {
                    let x = CGFloat(Int.random(in: 0...300, using: &rng))
                    edit = .add([.text(TextElement(frame: CGRect(x: x, y: x, width: 80, height: 20), text: "r\(r.index)", fillColor: r.index % 2 == 0 ? .highlighterYellow : nil))])
                }
            }
            try doc.apply(edit, to: p)
            let ids = { (e: [CanvasElement]) in e.map { short($0.id) }.joined(separator: ",") }
            switch edit {
            case .add(let e): return "on \(short(p)): add \(ids(e))"
            case .remove(let r): return "on \(short(p)): remove \(r.map(short).joined(separator: ","))"
            case .replace(let r, let e): return "on \(short(p)): replace \(r.map(short).joined(separator: ",")) with \(ids(e))"
            case .update(let e): return "on \(short(p)): update \(ids(e))"
            }
        case .contest:
            // The newest of its top few entries that this device already has some of.
            guard let o = reps.filter({ $0 !== r && $0.doc != nil }).randomElement(using: &rng) else { return "nothing to contest" }
            // Its next undo adds or removes a page: trash and restore it here (or restore and trash it again), so only
            // the page's trash stamp tells the undo that this device acted since.
            if let p = firstPagePart(o.doc.undoStack.last), doc.notebook.sync?.pages[p] != nil,
               case let wasLive = doc.notebook.pages.contains(where: { $0.id == p }),
               wasLive || doc.trashedPages.contains(where: { $0.info.id == p }) {   // not trashed past the horizon
                if wasLive { try doc.removePage(p); _ = try doc.restoreTrashedPage(p) }
                else { _ = try doc.restoreTrashedPage(p); try doc.removePage(p) }
                // Both steps count as editing every id on it, though its live state ends where it began.
                editedHere[r.index, default: []].formUnion(try doc.content(for: p).elements.map(\.id))
                forced[r.index, default: []].append(.send)
                contested[r.index] = o.index
                return "r\(o.index)'s page entry: \(wasLive ? "trashed and restored" : "restored and trashed") \(short(p))"
            }
            var found: (page: UUID, targets: [CanvasElement])?
            for entry in o.doc.undoStack.suffix(4).reversed() {
                guard let (p, d) = firstElementsPart(entry), doc.notebook.pages.contains(where: { $0.id == p }) else { continue }
                let ids = Set(d.remove.map(\.id) + d.insert.map(\.element.id))
                let targets = try doc.content(for: p).elements.filter { ids.contains($0.id) }
                if !targets.isEmpty { found = (p, targets); break }
            }
            guard let (p, targets) = found else { return "r\(o.index)'s entries: none of them here" }
            let edit: NotebookDocument.PageEdit
            switch Int.random(in: 0..<3, using: &rng) {
            case 0: edit = .remove(pick(targets, upTo: 2).map(\.id))
            case 1:
                let dx = Float(Int.random(in: 1...20, using: &rng))
                edit = .update(pick(targets, upTo: 3).map { e in
                    switch e {
                    case .stroke(var s): s.points = s.points.map { var q = $0; q.x += dx; return q }; return .stroke(s)
                    case .text(var t): t.frame = t.frame.offsetBy(dx: CGFloat(dx), dy: 0); return .text(t)
                    case .image: return e
                    }
                })
            default:
                let color = nextColour()
                edit = .update(pick(targets, upTo: 3).map { e in
                    switch e {
                    case .stroke(var s): s.color = color; return .stroke(s)
                    case .text(var t): t.color = color; return .text(t)
                    case .image: return e
                    }
                })
            }
            try doc.apply(edit, to: p)
            forced[r.index, default: []].append(.send)
            contested[r.index] = o.index
            return "r\(o.index)'s entry on \(short(p))"
        case .undo, .redo:
            lastUndo = op == .undo ? try doc.undo() : try doc.redo()
            return lastUndo.map { $0.skipped > 0 ? "skipped \($0.skipped)" : "" } ?? "nothing to do"
        case .pageAdd:
            return short(try doc.addPage(at: Int.random(in: 0...pageCount, using: &rng)).id)
        case .pageRemove:
            guard pageCount > 1, let p = doc.notebook.pages.randomElement(using: &rng)?.id else { return "kept the last page" }
            try doc.removePage(p)
            return short(p)
        case .pageMove:
            guard pageCount > 1 else { return "one page" }
            let (from, to) = (Int.random(in: 0..<pageCount, using: &rng), Int.random(in: 0..<pageCount, using: &rng))
            try doc.movePage(from: from, to: to)
            return "\(from) -> \(to)"
        case .pageDuplicate:
            guard let p = doc.notebook.pages.randomElement(using: &rng)?.id else { return "no page" }
            return "\(short(p)) -> \(short(try doc.duplicatePage(p).id))"
        case .insertPDF:
            return try doc.insertPDFPages(data: pdf, at: Int.random(in: 0...pageCount, using: &rng)).map { short($0.id) }.joined(separator: ",")
        case .rotate:
            // Turns only live pages, like the editor; the turn then reaches trashed pages, duplicates and history
            // through the other ops (trash, restoreTrashedPage, pageDuplicate, restoreVersion, undo, relaunch).
            guard let p = page(r) else { return "no live page" }
            let turns: Int = [1, 3, 2].randomElement(using: &rng)!
            let isPDF: Bool = doc.notebook.pages.first(where: { $0.id == p })?.pdfBacking != nil
            try doc.rotatePages([p], quarterTurns: turns)
            return "\(short(p)) by \(turns)" + (isPDF ? " (PDF)" : "")
        case .rename:
            let title = "r\(r.index) \(log.count)"
            if Bool.random(using: &rng) { try doc.setTitle(title) } else { try r.store.renameNotebook(id, to: title) }
            return title
        case .favourite:
            try r.store.setFavorite(id, !doc.notebook.isFavorite)
        case .trash:
            try r.store.trashNotebook(id)
        case .restore:
            try r.store.restoreNotebook(id)
        case .restoreVersion:
            let pages = doc.notebook.sync!.pages.keys.sorted { $0.uuidString < $1.uuidString }
            guard let p = pages.randomElement(using: &rng),
                  let v = doc.writer.records(p, package: doc.packageURL).randomElement(using: &rng) else { return "no versions" }
            let t = try doc.writer.versionContent(p, id: v.id, package: doc.packageURL)
            if t.missing > 0 { fail("(e) r\(r.index): \(v.reason) version \(short(v.id)) of \(short(p)) misses \(t.missing) values") }
            do { try doc.restore(p, to: t.elements, paper: t.paper, links: t.links, shape: t.shape) } catch StorageError.pageNotFound(p) where gc {
                return "\(short(p)) trashed past the GC horizon"   // may be collected elsewhere: never comes back
            }
            return "\(short(p)) to \(v.reason) \(short(v.id)) (\(t.elements.count) elements)"
        case .restoreTrashedPage:
            // The trash lists what may still come back (nothing trashed past the GC horizon).
            guard let info = doc.trashedPages.randomElement(using: &rng)?.info else { return "nothing trashed" }
            return short(try doc.restoreTrashedPage(info.id).id)
        case .pageTag:
            let live = Set(r.store.tags.map(\.id))
            let tags = Set(tagPool.filter { live.contains($0) && Bool.random(using: &rng) })
            if Int.random(in: 0..<3, using: &rng) < 2 {
                guard let p = page(r) else { return "no live page" }
                try doc.setTags(tags, forPage: p)
                return "editor \(short(p)): \(tags.map(short).sorted())"
            }
            // The tag view's path: any page, live or trashed.
            guard let p = doc.notebook.sync!.pages.keys.sorted(by: UUID.precedes).randomElement(using: &rng) else { return "no page" }
            try r.store.setPageTags(notebookID: id, pageID: p, tags)
            return "store \(short(p)): \(tags.map(short).sorted())"
        case .pageLink:
            guard let p = page(r) else { return "no live page" }
            var links = doc.notebook.pages.first { $0.id == p }!.links
            if !links.isEmpty && Bool.random(using: &rng) {
                let gone = links.remove(at: Int.random(in: 0..<links.count, using: &rng))
                try doc.setLinks(links, forPage: p)
                return "\(short(p)) remove \(short(gone.id))"
            }
            let trashed = doc.notebook.sync!.trashedPages.map(\.id)
            let target = [doc.notebook.pages.randomElement(using: &rng)?.id, trashed.randomElement(using: &rng), UUID(), nil].randomElement(using: &rng)!
            let link = PageLink(rect: CGRect(x: 1, y: 1, width: 10, height: 10), target: LinkTarget(notebookID: id, pageID: target))
            try doc.setLinks(links + [link], forPage: p)
            return "\(short(p)) add \(short(link.id))"
        case .deleteTag:
            guard !deletedTag.contains(r.index), let t = r.store.tags.randomElement(using: &rng)?.id else { return "already deleted one" }
            deletedTag.insert(r.index)
            libraryDeleted.insert(t)
            try r.store.deleteTag(t)
            return short(t)
        case .recording:
            // Sidecar items (ADR-013): a few bytes of "audio" per recording, so the asset path syncs too.
            let live = try r.store.recordings(in: id)
            if let gone = live.randomElement(using: &rng), Bool.random(using: &rng) {
                try r.store.deleteRecording(gone.id, in: id)
                return "delete \(short(gone.id))"
            }
            let file = testTempURL("MarginSyncAudio", isDirectory: false)
            try Data("r\(r.index) \(log.count)".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let made = try r.store.addRecording(notebookID: id, fileAt: file, startedAt: Date(timeIntervalSince1970: Double(r.time.ms) / 1000), duration: 1)
            return "add \(short(made.id))"
        case .card:
            let live = try r.store.cards(in: id)
            guard var card = live.randomElement(using: &rng)?.card, Int.random(in: 0..<4, using: &rng) > 0 else {
                let card = Card(front: "r\(r.index) \(log.count)", createdAt: Date(timeIntervalSince1970: Double(r.time.ms) / 1000))
                try r.store.addCards([card], to: id)
                return "add \(short(card.id))"
            }
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: card.front += " f\(r.index)"; try r.store.updateCard(card, in: id); return "front \(short(card.id))"
            case 1: card.back += " b\(r.index)"; try r.store.updateCard(card, in: id); return "back \(short(card.id))"
            case 2: try r.store.review(card.id, grade: Grade.allCases.randomElement(using: &rng)!, in: id); return "review \(short(card.id))"
            default: try r.store.deleteCard(card.id, in: id); return "delete \(short(card.id))"
            }
        case .save:
            try doc?.save()
        case .send:
            let partial = !forcedNow && Int.random(in: 0..<10, using: &rng) < 7
            try await send(r, partial: partial)
            return partial ? "partial" : "all"
        case .fetch:
            let partial = !forcedNow && Int.random(in: 0..<10, using: &rng) < 7
            let slice = try await fetch(r, partial: partial)
            return "\(partial ? "partial" : "all") in slices of \(slice), cursor \(r.cursor)/\(cloud.head), \(r.parked.count) parked"
        case .folder:
            return try folderOp(r)
        case .smartFolder:
            let live = r.store.smartFolders
            if let f = live.randomElement(using: &rng), Bool.random(using: &rng) {
                if Bool.random(using: &rng) { try r.store.deleteSmartFolder(f.id); libraryDeleted.insert(f.id); return "delete \(short(f.id))" }
                try r.store.updateSmartFolder(f.id, name: "s r\(r.index) \(log.count)")
                return "rename \(short(f.id))"
            }
            let made = try r.store.createSmartFolder(name: "s r\(r.index)", query: LibraryQuery(rules: [.tagsAny([tagPool[0]])]))
            libraryMade.insert(made.id)
            return "create \(short(made.id))"
        case .tagEdit:
            if let t = r.store.tags.randomElement(using: &rng), Bool.random(using: &rng) {
                try r.store.renameTag(t.id, to: "t r\(r.index) \(log.count)")
                return "rename \(short(t.id))"
            }
            let made = try r.store.createTag(name: "t r\(r.index) \(log.count)")
            libraryMade.insert(made.id)
            return "create \(short(made.id))"
        case .scratchNew:
            guard scratch.count < 3 else { return "three already" }
            let id = try r.store.createNotebook(title: "scratch r\(r.index)", coverColor: .black).id
            scratch.append(id)
            return short(id)
        case .scratchDraw, .scratchRecolour:
            // A unique colour per write, saved at once: the purge oracle tracks every stroke by its newest colour.
            guard let id = scratch.filter({ r.store.notebooks.map(\.id).contains($0) }).randomElement(using: &rng) else { return "no scratch here" }
            let d = try r.store.openNotebook(id, touch: false)
            guard let p = d.notebook.pages.first?.id else { return "no page" }
            let colour = nextColour()
            let strokeID: UUID
            if op == .scratchRecolour {
                // An existing stroke (often another device's): same element count, so only its stamps show the edit.
                let strokes = try d.content(for: p).elements.compactMap { e -> Stroke? in if case .stroke(let s) = e { s } else { nil } }
                guard var s = strokes.randomElement(using: &rng) else { return "nothing to recolour" }
                s.color = colour
                try d.apply(.update([.stroke(s)]), to: p)
                strokeID = s.id
            } else {
                let e = inkStroke(Float(colourCount), color: colour)
                try d.apply(.add([e]), to: p)
                strokeID = e.id
            }
            try d.save()
            let stamp = try d.loadContent(p, allowUnlisted: true).sync!.meta[strokeID]!.ss
            scratchStrokes[strokeID, default: (id, [])].writes.append((stamp, colour))
            return "\(short(id)) \(short(strokeID)) colour \(colourCount)"
        case .scratchCard:
            guard let id = scratch.filter({ r.store.notebooks.map(\.id).contains($0) }).randomElement(using: &rng) else { return "no scratch here" }
            let front = "card \(log.count) r\(r.index)"
            try r.store.addCards([Card(front: front, createdAt: Date(timeIntervalSince1970: Double(r.time.ms) / 1000))], to: id)
            scratchCards[id, default: []].insert(front)
            return "\(short(id)) \(front)"
        case .scratchPurge:
            // Late in the run, so scratch notebooks hold synced work; the purger first writes newer stamps of its
            // own (a card), which a single max stamp per notebook used to mistake for having seen everything.
            guard purgedScratch == nil, log.count >= reps.count * 150,
                  let id = scratch.filter({ r.store.notebooks.map(\.id).contains($0) }).randomElement(using: &rng) else { return "none" }
            let own = "card \(log.count) r\(r.index) purger"
            try r.store.addCards([Card(front: own, createdAt: Date(timeIntervalSince1970: Double(r.time.ms) / 1000))], to: id)
            scratchCards[id, default: []].insert(own)
            let cards = Set(try r.store.cards(in: id).filter { $0.deletedAt == nil }.map(\.card.front))
            purgedScratch = (id, try colours(of: id, in: r.store), cards)
            try r.store.purgeNotebook(id)
            return "\(short(id)), saw \(purgedScratch!.seen.count) strokes, \(cards.count) cards"
        case .relaunch:
            let saving = Bool.random(using: &rng)
            try r.relaunch(saving: saving)
            await r.retryParked(all: true)   // the adapter retries its whole inbox at start
            try r.openDoc()
            if !saving, r.doc != nil {
                // Unsaved work is gone. It never reached the server either: send saves first.
                let held = try heldIDs(r.doc)
                created = created.filter { $0.value != r.index || held.all.contains($0.key) }
                createdPages = createdPages.filter { $0.value != r.index || held.pages.contains($0.key) }
                let kept = marks(r.doc)
                marked = marked.filter { $0.value != r.index || kept.contains($0.key) }
            }
            return saving ? "after save" : "without save"
        case .horizon:
            // Once a run: every device's clock moves past the GC horizon, then this one collects (ADR-024).
            guard !jumped else { return "already jumped" }
            jumped = true
            for x in reps { x.time.ms += SyncGC.horizonMillis + 86_400_000 }
            // With GC on, deletes from before the jump are now past the horizon: undo and redo may skip them (rule
            // (a)), so (k) can't expect those entries back exactly. With GC off nothing changes at the horizon.
            if gc {
                for i in undoMirror.keys { undoMirror[i] = undoMirror[i]?.map { _ in nil } }
                for i in redoMirror.keys { redoMirror[i] = redoMirror[i]?.map { _ in nil } }
            }
            return try await collect(r)
        case .clockJump:
            if Bool.random(using: &rng) {
                r.time.ms -= UInt64.random(in: 1...86_400_000, using: &rng)
                return "back"
            }
            r.time.ms += UInt64.random(in: 1...7_200_000, using: &rng)
            return "forward"
        }
        return ""
    }
}

/// MARGIN_SYNC_SEEDS=<n> runs n seeds (default 2). Odd seeds use 4 replicas.
/// MARGIN_SYNC_STREAM=<k> shifts the random stream (k << 32 added to each seed's generator start; default 0).
/// MARGIN_SYNC_GC=1 turns tombstone GC on for every replica (off by default, like the app; ADR-024).
/// MARGIN_SYNC_MIX=undo picks edits, version restores and undos far more often (hunts undo bugs).
@Test @MainActor func replicasConvergeUnderRandomEditsAndDelivery() async {
    let env = ProcessInfo.processInfo.environment
    let seeds = Int(env["MARGIN_SYNC_SEEDS"] ?? "") ?? 2
    let stream = UInt64(env["MARGIN_SYNC_STREAM"] ?? "") ?? 0, gc = env["MARGIN_SYNC_GC"] == "1"
    var exact = 0, skipped = 0, kept = 0
    // Runs aren't exactly repeatable (see ConvergenceRun), so a few seeds can, by chance, never skip or keep.
    // Add seeds, up to 8 in all, until every undo oracle has run, instead of failing on bad luck.
    var seed: UInt64 = 0
    while seed < UInt64(max(1, seeds)) || (exact == 0 || skipped == 0 || kept == 0) && seed < UInt64(max(seeds, 8)) {
        let run = ConvergenceRun(seed: seed, stream: stream, gc: gc)
        await run.run(replicas: 3 + Int(seed % 2), opsEach: 500)
        (exact, skipped, kept) = (exact + run.exactUndos, skipped + run.skippedUndos, kept + run.keptChecked)
        seed += 1
    }
    // The undo oracles ran: (k) compared real entries, some undo skipped parts, and (l) checked a kept version.
    #expect(exact > 0 && skipped > 0 && kept > 0,
            "undo oracles barely ran: \(exact) exact, \(skipped) with skips, \(kept) kept versions checked")
}

/// A page duplicated and then lost to a relaunch without saving leaves its ink chunks pending. They must ack as
/// gone, or the device never settles (found by the convergence run: "did not quiesce", one inkChunk stuck).
@Test @MainActor func chunksOfAPageLostBeforeSavingStopBeingPending() async throws {
    let reps = try replicas(1, clocks: [epoch]).reps
    let (a, cloud) = (reps[0], FakeCloud())
    try a.doc.apply(.add([inkStroke(5)]), to: a.doc.notebook.pages[0].id)
    try await a.send(to: cloud)
    #expect(a.store.sync.pending.isEmpty)

    let copy = try a.doc.duplicatePage(a.doc.notebook.pages[0].id).id
    try a.store.addCards([Card(front: "q", createdAt: .now)], to: a.notebookID)   // a sidecar write persists pending.json, not the page
    try a.relaunch(saving: false)
    #expect(!a.doc.notebook.pages.contains { $0.id == copy })
    #expect(a.store.sync.pending.contains { $0.kind == .inkChunk && $0.name.hasPrefix(copy.uuidString) })
    try await a.send(to: cloud)
    #expect(a.store.sync.pending.isEmpty)
}

// MARK: Benchmark

@Test @MainActor func benchMergeTwoDiverged5kStrokePages() throws {
    let reps = try replicas(2, clocks: [epoch, epoch + 1]).reps
    let (a, b) = (reps[0], reps[1])
    let page = a.doc.notebook.pages[0].id
    a.store.sync.clearPending(a.store.sync.pending)
    try a.doc.apply(.add((0..<5_000).map { inkStroke(Float($0), points: 100) }), to: page)
    try b.doc.apply(.add((0..<5_000).map { inkStroke(Float($0) + 0.5, points: 100) }), to: page)
    let built = try records(b.store.sync.pending, of: b.doc).values.compactMap { $0 }
    let chunks = built.filter { $0.key.kind == .inkChunk }
    _ = try SyncMerge.apply(try built.filter { $0.key.kind != .inkChunk }.map(RecordCodec.decode), to: a.doc, tracker: a.store.sync)

    // Decode + merge, one chunk at a time, as fetched records arrive.
    var total = Duration.zero, worst = Duration.zero
    for chunk in chunks {
        let start = ContinuousClock.now
        _ = try SyncMerge.apply([try RecordCodec.decode(chunk)], to: a.doc, tracker: a.store.sync)
        let d = ContinuousClock.now - start
        total += d
        worst = max(worst, d)
    }
    let start = ContinuousClock.now
    try a.doc.save()
    let save = ContinuousClock.now - start
    print("[bench] merge two diverged 5k-stroke pages: \(chunks.count) chunks (\(chunks.map(\.payload.count).reduce(0, +) / 1024) KiB compressed) "
          + "in \(total), worst chunk \(worst) (budget 150 ms), then save \(save)")
    #expect(worst < .milliseconds(150))
    #expect(try a.doc.content(for: page).elements.count == 10_000)
    try checkInvariants(a.doc)
}

/// A contest is one op but two undo steps: it trashes a page and restores it. With the undo stack full its length stays
/// the same, so the mirror of (k) took the two for one. It was then one step behind: undoing the trash was checked
/// against the step below it, here a move on another page ("has another geometry", nothing skipped).
@Test @MainActor func undoMirrorKeepsStepWhenAContestMakesTwoStepsOnAFullStack() async throws {
    let run = ConvergenceRun(seed: 0)
    (run.notebookID, run.reps, run.pristine) = try replicas(2, clocks: [epoch, epoch + 1])
    defer { for root in [run.pristine!] + run.reps.map(\.root) { try? FileManager.default.removeItem(at: root) } }
    let (a, b) = (run.reps[0], run.reps[1])
    // The other device's newest step adds a page, so that page is what the contest trashes and restores.
    try b.doc.addPage()
    var rng = SplitMix64(seed: 1)
    try await b.portSend(to: run.cloud, partial: false, rng: &rng)
    try await a.portFetch(from: run.cloud, partial: false, sliceSize: 8, rng: &rng)

    let page = a.doc.notebook.pages[0].id, ink = inkStroke(1)
    for i in 1..<NotebookDocument.undoLimit {
        try await run.act(.draw, on: a, step: i) { try a.doc.apply(.add([i == 1 ? ink : inkStroke(Float(i))]), to: page); return "" }
    }
    try await run.act(.lassoMove, on: a, step: 0) { try a.doc.apply(.update([inkStroke(300, id: ink.id)]), to: page); return "" }
    #expect(a.doc.undoStack.count == NotebookDocument.undoLimit)
    try await run.act(.contest, on: a, step: 0)
    #expect(a.doc.undoStack.count == NotebookDocument.undoLimit)
    for _ in 0..<3 { try await run.act(.undo, on: a, step: 0) }   // the restore, the trash, the move
    #expect(try a.doc.content(for: page).elements.first == ink)
    #expect(run.failures == [])
    #expect(run.exactUndos == 1)   // the move, checked against its own step
}
