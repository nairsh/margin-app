import Foundation
import Testing
@testable import MarginCore

/// Random work on one notebook while saves and page reads run at the same time: edits, page changes, undo and redo,
/// pages leaving memory, versions restored, and the app closed and opened again. After each step the notebook must show
/// exactly what was made, and after each save the disk must hold it. MARGIN_SAVE_SEEDS=<n> runs n seeds (default 6).
@Test @MainActor func nothingIsLostWhileSavingAndLoading() async throws {
    let seeds = UInt64(ProcessInfo.processInfo.environment["MARGIN_SAVE_SEEDS"] ?? "") ?? 6
    let first = UInt64(ProcessInfo.processInfo.environment["MARGIN_SAVE_FIRST_SEED"] ?? "") ?? 0
    for seed in first..<(first + seeds) { try await saveAndLoad(seed: seed) }
}

/// Holds the main actor, as slow work there does.
func keepBusy(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

/// A notebook as the user sees it.
private struct Seen: Equatable {
    var title: String
    var order: [UUID]
    var ink: [UUID: [CanvasElement]]
}

@MainActor private func saveAndLoad(seed: UInt64) async throws {
    var rng = SplitMix64(seed: seed)
    let root = syncRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var store = try freshStore(root)
    var doc = try store.newNotebook().doc
    let id = doc.notebook.id
    await doc.loadUndo()
    var now = Seen(title: doc.notebook.title, order: doc.notebook.pages.map(\.id), ink: [doc.notebook.pages[0].id: []])
    var back: [Seen] = [], forward: [Seen] = [], log: [String] = []
    var reads: [Task<Void, Never>] = [], saves: [Task<Void, Never>] = []

    func onScreen(_ doc: NotebookDocument) throws -> Seen {
        Seen(title: doc.notebook.title, order: doc.notebook.pages.map(\.id),
             ink: Dictionary(uniqueKeysWithValues: try doc.notebook.pages.map { ($0.id, try doc.content(for: $0.id).elements) }))
    }
    func check(_ got: Seen, _ what: String) -> Bool {
        guard got != now else { return true }
        let pages = now.order.filter { got.ink[$0] != now.ink[$0] }.map { p in
            "page \(now.order.firstIndex(of: p)!): \(got.ink[p]?.count ?? -1) elements, not \(now.ink[p]!.count)"
        }
        Issue.record("seed \(seed), \(what): \(pages) order \(got.order == now.order) title \(got.title == now.title)\n\(log.suffix(40).joined(separator: " "))")
        return false
    }
    func finishTasks() async {
        for t in reads + saves { await t.value }
        reads = []; saves = []
    }

    for _ in 0..<160 {
        let page = now.order.randomElement(using: &rng)!, ink = now.ink[page]!
        let pick = Array(ink.shuffled(using: &rng).prefix(Int.random(in: 1...4, using: &rng)))
        let steps = doc.undoStack.count, was = now
        var edited = false
        switch Int.random(in: 0..<27, using: &rng) {
        case 0..<5:
            // Often enough to pass 128, where a save only appends to the page's file.
            let n = Int.random(in: 0..<6, using: &rng) == 0 ? 140 : Int.random(in: 1...3, using: &rng)
            let new = (0..<n).map { inkStroke(Float($0)) }
            try doc.apply(.add(new), to: page)
            now.ink[page]! += new
            edited = true; log.append("add\(n)")
        case 5 where !pick.isEmpty:
            try doc.apply(.remove(pick.map(\.id)), to: page)
            now.ink[page]!.removeAll { e in pick.contains { $0.id == e.id } }
            edited = true; log.append("erase")
        case 6 where !pick.isEmpty:
            let moved = Dictionary(uniqueKeysWithValues: pick.map { ($0.id, $0.moved(by: 5)) })
            try doc.apply(.update(Array(moved.values)), to: page)
            now.ink[page] = ink.map { moved[$0.id] ?? $0 }
            edited = true; log.append("move")
        case 7 where now.order.count < 6:
            let at = Int.random(in: 0...now.order.count, using: &rng)
            let new = try doc.addPage(at: at).id
            now.order.insert(new, at: at); now.ink[new] = []
            edited = true; log.append("addPage")
        case 8 where now.order.count > 1:
            try doc.removePage(page)
            now.order.removeAll { $0 == page }; now.ink[page] = nil
            edited = true; log.append("removePage")
        case 9 where now.order.count > 1:
            let to = now.order.filter { $0 != page }.randomElement(using: &rng)!
            guard !pick.isEmpty else { continue }
            try doc.moveElements(Set(pick.map(\.id)), from: page, to: to)
            now.ink[page]!.removeAll { e in pick.contains { $0.id == e.id } }
            // New ids there: only their number and the ink before them are known here.
            let there = try doc.content(for: to).elements, before = now.ink[to]!
            #expect(there.count == before.count + pick.count && Array(there.prefix(before.count)) == before, "seed \(seed)")
            now.ink[to] = there
            edited = true; log.append("moveToPage")
        case 10:
            try doc.setTitle("T\(Int.random(in: 0..<1000, using: &rng))")
            now.title = doc.notebook.title
            edited = true; log.append("title")
        case 11, 12:
            guard let want = back.popLast() else { continue }
            #expect(try doc.undo()?.skipped == 0, "seed \(seed)")
            forward.append(now); now = want
            log.append("undo")
        case 13:
            guard let want = forward.popLast() else { continue }
            #expect(try doc.redo()?.skipped == 0, "seed \(seed)")
            back.append(now); now = want
            log.append("redo")
        case 14, 15:
            let d = doc
            saves.append(Task { try? await d.saveInBackground() })
            log.append("saveBegins")
        case 16:
            log.append("save")
            try await doc.saveInBackground()
        case 17, 18:
            doc.trimCache(keeping: Set(now.order.filter { _ in Bool.random(using: &rng) }))
            log.append("trim")
        case 19..<22:
            let d = doc
            reads.append(Task { _ = try? await d.loadContent(for: page, includingTrashed: true) })
            log.append("readBegins")
        case 22, 23:
            log.append("wait")
            if Bool.random(using: &rng) { await Task.yield() } else { try await Task.sleep(for: .milliseconds(2)) }
        case 24:
            // The worker finishes while the main actor is busy: its answer arrives late.
            log.append("busy")
            await Task.yield()
            keepBusy(0.003)
        case 25:
            let versions = await doc.versions(of: page)
            guard let v = versions.randomElement(using: &rng), let shown = try? await doc.content(of: v), shown.missing == 0 else { continue }
            try await doc.restore(v)
            let got = try doc.content(for: page).elements
            // An erased stroke comes back under its own id: nothing is collected in this test.
            #expect(got == shown.elements, "seed \(seed): restore")
            now.ink[page] = got
            log.append("restore")
            edited = doc.undoStack.count > steps
        case 26:
            log.append("reopen")
            try await doc.saveInBackground()
            await finishTasks()
            try await doc.saveInBackground()
            store = try freshStore(root)
            doc = try store.openNotebook(id)
            await doc.loadUndo()
            #expect(doc.undoStack.count == min(back.count, NotebookDocument.undoLimit), "seed \(seed)")
            guard check(try onScreen(doc), "after opening again") else { return }
        default:
            continue
        }
        if edited, doc.undoStack.count > steps { back.append(was); forward = [] }
        // Only the page that is worked on: reading them all would leave nothing for the reads running beside this.
        if now.order.contains(page), Int.random(in: 0..<3, using: &rng) == 0 {
            guard try doc.content(for: page).elements == now.ink[page] else { _ = check(try onScreen(doc), "after a step"); return }
        }
        if Int.random(in: 0..<20, using: &rng) == 0 {
            log.append("[disk]")
            try doc.save()
            guard check(try onScreen(try freshStore(root).openNotebook(id)), "on disk") else { return }
        }
    }
    await finishTasks()
    guard check(try onScreen(doc), "at the end") else { return }
    try await doc.saveInBackground()
    guard check(try onScreen(try freshStore(root).openNotebook(id)), "on disk at the end") else { return }
    while let want = back.popLast() {
        #expect(try doc.undo()?.skipped == 0, "seed \(seed)")
        now = want
        guard check(try onScreen(doc), "undo at the end, \(back.count) left") else { return }
    }
}
