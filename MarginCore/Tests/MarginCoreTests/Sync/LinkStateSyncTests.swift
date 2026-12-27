import Foundation
import Testing
@testable import MarginCore

// A link target that isn't on this device says why: not synced yet (a fetch is under way), not found (after a
// complete fetch), or purged. A closed target's notebook.json is read off the main actor.

@Test @MainActor func aLinkTargetNotHereSaysWhetherItIsNotSyncedNotFoundOrPurged() async throws {
    let a = try freshStore(), b = try freshStore()
    let y = try a.createNotebook(title: "Y", coverColor: .black).id
    let x = try a.createNotebook(title: "X", coverColor: .black)
    let target = LinkTarget(notebookID: x.id, pageID: x.firstPageID)
    let docY = try a.openNotebook(y)
    try docY.setLinks([PageLink(rect: CGRect(x: 0, y: 0, width: 40, height: 16), target: target)], forPage: docY.notebook.pages[0].id)
    try docY.save()
    let sent = try sendAll(a)

    // The link arrives before its target: a fetch is under way, so the target may still come.
    _ = await b.applyIncoming(sent.filter { $0.key.notebookID != x.id })
    #expect(await b.state(of: target) == .notSynced)
    #expect(await b.state(of: LinkTarget(notebookID: x.id)) == .notSynced)
    // The fetch reached the end of the server's changes without it.
    try b.sync.noteCompleteFetch()
    #expect(await b.state(of: target) == .notFound)
    // It arrives; B never opened X, so its notebook.json is read (off the main actor).
    _ = await b.applyIncoming(sent.filter { $0.key.notebookID == x.id })
    #expect(await b.state(of: target) == .ok(pageIndex: 0))
    try b.sync.noteCompleteFetch()
    #expect(await b.state(of: LinkTarget(notebookID: x.id, pageID: UUID())) == .notFound)

    // Deleted for good on A: purged on B too, whether or not a fetch is under way.
    try a.trashNotebook(x.id)
    try a.purgeNotebook(x.id)
    _ = await b.applyIncoming(try sendAll(a))
    #expect(b.summaries[x.id] == nil)
    #expect(await b.state(of: target) == .purged)
    try b.sync.noteCompleteFetch()
    #expect(await b.state(of: target) == .purged)
}
