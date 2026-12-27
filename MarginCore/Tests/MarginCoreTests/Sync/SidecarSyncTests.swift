import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: Sidecar items (ADR-013 recordings and cards as records)

/// A few bytes standing in for an audio file.
private func tinyAudio(_ text: String) throws -> URL {
    let url = testTempURL("MarginSyncAudio", isDirectory: false)
    try Data(text.utf8).write(to: url)
    return url
}

@Test @MainActor func sidecarEditsMarkTheirRecordsPending() throws {
    let (nb, reps, _) = try replicas(1, clocks: [epoch])
    let store = reps[0].store
    store.sync.clearPending(store.sync.pending)

    let audio = try tinyAudio("a")
    let rec = try store.addRecording(notebookID: nb, fileAt: audio, startedAt: Date(timeIntervalSince1970: 1), duration: 2)
    #expect(store.sync.pending == [.recording(nb, rec.id), .asset(nb, sha: rec.assetID)])

    store.sync.clearPending(store.sync.pending)
    let card = Card(front: "q")
    try store.addCards([card], to: nb)
    #expect(store.sync.pending == [.card(nb, card.id)])

    // An edit that changes nothing marks nothing.
    store.sync.clearPending(store.sync.pending)
    try store.updateCard(card, in: nb)
    #expect(store.sync.pending.isEmpty)
    try store.deleteCard(card.id, in: nb)
    #expect(store.sync.pending == [.card(nb, card.id)])

    // Pending is on disk before the sidecar write returns (outbox rule): a fresh tracker sees it.
    #expect(SyncTracker(rootURL: reps[0].root).pending == [.card(nb, card.id)])
    // A full resend covers sidecar items, deleted ones too, and the recording's asset.
    #expect(allKeys(reps[0].doc).isSuperset(of: [.recording(nb, rec.id), .asset(nb, sha: rec.assetID), .card(nb, card.id)]))
}

@Test @MainActor func sidecarItemsConvergeAcrossDevices() async throws {
    let (nb, reps, _) = try replicas(2, clocks: [epoch, epoch + 50])
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())

    let audio = try tinyAudio("lecture")
    let rec = try a.store.addRecording(notebookID: nb, fileAt: audio, startedAt: Date(timeIntervalSince1970: 10), duration: 3)
    var card = Card(front: "front", back: "back")
    try a.store.addCards([card], to: nb)
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)
    #expect(try b.store.recordings(in: nb) == [rec])
    #expect(FileManager.default.fileExists(atPath: b.doc.assetURL(rec.assetID).path))
    #expect(try b.store.cards(in: nb).map(\.card) == [card])

    // Concurrent edits: A fixes the front, B the back and reviews; B deletes the recording. All of it survives.
    card.front = "front A"
    try a.store.updateCard(card, in: nb)
    var fromB = card
    fromB.front = "front"
    fromB.back = "back B"
    try b.store.updateCard(fromB, in: nb)
    try b.store.review(card.id, grade: .good, in: nb, now: Date(timeIntervalSince1970: 100))
    try b.store.deleteRecording(rec.id, in: nb)
    try await exchange(reps, through: cloud, rounds: 3)
    for r in reps {
        let cards = try r.store.cards(in: nb)
        #expect(cards.map(\.card.front) == ["front A"] && cards.map(\.card.back) == ["back B"])
        #expect(cards.first?.review.repetitions == 1)
        #expect(try r.store.recordings(in: nb).isEmpty)
        #expect(r.store.sync.pending.isEmpty)
    }
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
}

@Test @MainActor func aNewerSidecarFileHoldsIncomingItemsAndIsKept() async throws {
    let (nb, reps, _) = try replicas(2, clocks: [epoch, epoch + 50])
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())
    let card = Card(front: "q")
    try a.store.addCards([card], to: nb)
    try await a.send(to: cloud)

    let newer = Data(#"{"format":2,"items":[]}"#.utf8)
    try newer.write(to: b.doc.packageURL.appending(path: CardState.fileName))
    let values = try cloud.changes(after: 0).map { try RecordCodec.decode($0.record) }
    let result = try SyncMerge.apply(values, to: b.doc, tracker: b.store.sync)
    #expect(result.failed.keys.contains(.card(nb, card.id)))
    #expect(try Data(contentsOf: b.doc.packageURL.appending(path: CardState.fileName)) == newer)
}

@Test @MainActor func aNewerSidecarFileHoldsOnlyItsOwnOutgoingKeys() throws {
    let (nb, reps, _) = try replicas(1, clocks: [epoch])
    let a = reps[0]
    let card = Card(front: "q")
    try a.store.addCards([card], to: nb)
    try Data(#"{"format":2,"items":[]}"#.utf8).write(to: a.doc.packageURL.appending(path: CardState.fileName))
    let page = try #require(a.doc.notebook.pages.first).id
    let out = a.store.outgoingRecords(for: [.notebook(nb), .page(nb, page), .card(nb, card.id)])
    #expect(out[.notebook(nb)] != nil && out[.notebook(nb)]! != nil)
    #expect(out[.page(nb, page)] != nil && out[.page(nb, page)]! != nil)
    #expect(!out.keys.contains(.card(nb, card.id)), "left out, so it stays pending; nil would drop it")
}

@Test @MainActor func duplicatedSidecarItemsArePending() throws {
    let (nb, reps, _) = try replicas(1, clocks: [epoch])
    let store = reps[0].store
    let audio = try tinyAudio("dup")
    let rec = try store.addRecording(notebookID: nb, fileAt: audio, startedAt: Date(timeIntervalSince1970: 1), duration: 1)
    try store.addCards([Card(front: "q")], to: nb)
    let copy = try store.duplicateNotebook(nb).id
    let copiedRec = try #require(try store.recordings(in: copy).first)
    let copiedCard = try #require(try store.cards(in: copy).first)
    #expect(store.sync.pending.isSuperset(of: [.recording(copy, copiedRec.id), .asset(copy, sha: rec.assetID), .card(copy, copiedCard.card.id)]))
}
