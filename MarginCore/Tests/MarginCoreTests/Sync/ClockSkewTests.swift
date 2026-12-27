import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: Clock skew

@Test @MainActor func aSlowClockStillWinsWithACausallyLaterEdit() async throws {
    // A runs two hours fast, B two hours slow. B edits after seeing A's edits: B's values win everywhere.
    let reps = try replicas(2, clocks: [epoch + 7_200_000, epoch - 7_200_000]).reps
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())
    let page = a.doc.notebook.pages[0].id
    let stroke = inkStroke(5)
    try a.doc.setTitle("From A")
    try a.doc.apply(.add([stroke]), to: page)
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)
    #expect(b.doc.notebook.title == "From A")

    try b.doc.setTitle("From B")
    try b.doc.apply(.update([stroke.coloured(.white)]), to: page)
    try await b.send(to: cloud)
    try await a.fetch(from: cloud)
    #expect(a.doc.notebook.title == "From B")
    #expect(try a.doc.content(for: page).elements == [stroke.coloured(.white)])
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
}

@Test @MainActor func concurrentEditsUnderSkewConvergeOnTheLaterStamp() async throws {
    // Neither side saw the other: plain last-writer-wins by stamp, so the fast clock wins. Both sides agree.
    let reps = try replicas(2, clocks: [epoch + 7_200_000, epoch - 7_200_000]).reps
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())
    try b.doc.setTitle("Slow")
    try a.doc.setTitle("Fast")
    try await exchange(reps, through: cloud)
    #expect(a.doc.notebook.title == "Fast" && b.doc.notebook.title == "Fast")
    #expect(cloud.conflicts > 0)
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
}

/// S3 for page tags (ADR-010): a device two hours slow that removes a tag after fetching the add still wins.
@Test @MainActor func aSlowClockRemovesATagItHasSeen() async throws {
    let reps = try replicas(2, clocks: [epoch + 7_200_000, epoch - 7_200_000]).reps
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())
    let page = a.doc.notebook.pages[0].id, (tag, other) = (UUID(), UUID())
    try a.doc.setTags([tag, other], forPage: page)
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)
    #expect(b.doc.notebook.pages[0].tagIDs == [tag, other])

    try b.doc.setTags([other], forPage: page)
    try await b.send(to: cloud)
    try await a.fetch(from: cloud)
    #expect(a.doc.notebook.pages[0].tagIDs == [other])
    try checkInvariants(a.doc, "a")
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
}

/// Tag writes never raise page content, so tagging a page another device trashed (even from a faster clock,
/// even through the closed-notebook path on a trashed page) leaves it trashed. The tag still converges.
@Test @MainActor func taggingATrashedPageNeverRevivesIt() async throws {
    let (nb, reps, _) = try replicas(2, clocks: [epoch, epoch + 7_200_000])
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())
    try await exchange(reps, through: cloud, rounds: 1)
    let page = a.doc.notebook.pages[1].id, (t1, t2) = (UUID(), UUID())
    try a.doc.removePage(page)
    try b.doc.setTags([t1], forPage: page)          // B hasn't seen the trash; its clock is two hours ahead
    try a.store.setPageTags(notebookID: nb, pageID: page, [t2])   // a trashed page, tagged on A
    #expect(a.doc.notebook.sync!.trashedPages.first { $0.id == page }?.tagIDs == [t2])
    try await exchange(reps, through: cloud)
    for r in reps {
        #expect(!r.doc.notebook.pages.contains { $0.id == page })
        #expect(r.doc.notebook.sync!.trashedPages.first { $0.id == page }?.tagIDs == [t1, t2])
        try checkInvariants(r.doc, "r\(r.index)")
    }
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
}

/// Bookmarks follow the same rule as tags: bookmarking a page another device trashed (from a faster clock) keeps
/// it trashed, and the bookmark still converges.
@Test @MainActor func bookmarkingATrashedPageNeverRevivesIt() async throws {
    let reps = try replicas(2, clocks: [epoch, epoch + 7_200_000]).reps
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())
    try await exchange(reps, through: cloud, rounds: 1)
    let page = a.doc.notebook.pages[1].id
    try a.doc.removePage(page)
    try b.doc.setBookmark("Ch 2", forPage: page)        // B hasn't seen the trash; its clock is two hours ahead
    try await exchange(reps, through: cloud)
    for r in reps {
        #expect(!r.doc.notebook.pages.contains { $0.id == page })
        #expect(r.doc.notebook.sync!.trashedPages.first { $0.id == page }?.bookmark == "Ch 2")
        try checkInvariants(r.doc, "r\(r.index)")
    }
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
}

/// The randomized run's (d) case: a duplicate undone before it was sent reaches the others already trashed,
/// holding ink. They get a notice whether its ink comes with the page record (b) or in an earlier batch (c).
@Test @MainActor func aPageArrivingTrashedWithInkIsNoticedInAnyDeliveryOrder() async throws {
    let reps = try replicas(3, clocks: [epoch, epoch + 50, epoch + 90]).reps
    let (a, b, c, cloud) = (reps[0], reps[1], reps[2], FakeCloud())
    let page = a.doc.notebook.pages[0].id
    try a.doc.apply(.add([inkStroke(5), inkStroke(9)]), to: page)
    let copy = try a.doc.duplicatePage(page).id
    let ink = Set(try a.doc.content(for: copy).elements.map(\.id))
    try a.doc.undo()
    #expect(!a.doc.notebook.pages.contains { $0.id == copy } && ink.count == 2)
    try await a.send(to: cloud)

    try await b.fetch(from: cloud)
    #expect(b.trashNotices == [copy])

    let values = try cloud.changes(after: 0).map { try RecordCodec.decode($0.record) }
    let isInk = { (v: RecordValue) in if case .inkChunk = v { true } else { false } }
    let first = try SyncMerge.apply(values.filter(isInk), to: c.doc, tracker: c.store.sync)
    let second = try SyncMerge.apply(values.filter { !isInk($0) }, to: c.doc, tracker: c.store.sync)
    #expect(first.failed.isEmpty && second.failed.isEmpty)
    #expect(first.trashNotices.union(second.trashNotices) == [copy], "ink first, then the trashed page")

    for r in [a, b, c] {
        #expect(r.doc.notebook.sync?.trashedPages.contains { $0.id == copy } == true)
        #expect(Set(try r.doc.content(for: copy).elements.map(\.id)) == ink)
    }
    try c.doc.restoreTrashedPage(copy)
    #expect(Set(try c.doc.content(for: copy).elements.map(\.id)) == ink)
}

/// ADR-019: a duplicated page keeps the original's tags and links; the links get new ids, and both reach other devices.
@Test @MainActor func duplicatedPageCopiesTagsAndLinksAndTheySync() async throws {
    let reps = try replicas(2, clocks: [epoch, epoch + 50]).reps
    let (a, b, cloud) = (reps[0], reps[1], FakeCloud())
    let page = a.doc.notebook.pages[0].id
    let tag = UUID()
    let link = PageLink(rect: CGRect(x: 10, y: 10, width: 40, height: 20), target: LinkTarget(notebookID: a.notebookID, pageID: page, rect: nil))
    try a.doc.setTags([tag], forPage: page)
    try a.doc.setLinks([link], forPage: page)
    let copy = try a.doc.duplicatePage(page)
    #expect(copy.tagIDs == [tag])
    #expect(copy.links.count == 1 && copy.links[0].id != link.id && copy.links[0].rect == link.rect && copy.links[0].target == link.target)
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)
    let there = try #require(b.doc.notebook.pages.first { $0.id == copy.id })
    #expect(there.tagIDs == [tag] && there.links == copy.links)
    #expect(b.doc.notebook.pages.first { $0.id == page }?.links == [link], "the original keeps its own link")
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
}

@Test @MainActor func backwardClockJumpsNeverReuseOrLowerStamps() throws {
    let reps = try replicas(1, clocks: [epoch]).reps
    let r = reps[0]
    func titleStamp() -> Stamp { r.doc.notebook.sync!.stamps["title"]! }
    try r.doc.setTitle("one")
    let first = titleStamp()
    r.time.ms -= 86_400_000
    try r.doc.setTitle("two")
    let second = titleStamp()
    #expect(second > first && second.millis >= first.millis)
    // The clock survives a relaunch (clock.json), even with the wall clock a day behind.
    try r.relaunch(saving: true)
    r.time.ms -= 86_400_000
    try r.doc.setTitle("three")
    #expect(titleStamp() > second && titleStamp().millis >= second.millis)
    #expect(titleStamp().replica != second.replica)   // new launch, new replica id
}
