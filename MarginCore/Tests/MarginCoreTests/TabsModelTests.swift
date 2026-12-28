import Foundation
import Testing
@testable import MarginCore

private let a = UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!
private let b = UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!
private let c = UUID(uuidString: "00000000-0000-4000-8000-00000000000C")!
private let d = UUID(uuidString: "00000000-0000-4000-8000-00000000000D")!

@Test func restoredTabsKeepOnlyLiveNotebooksInOrder() {
    let tabs = TabsModel(restoring: [c.uuidString, "not-a-uuid", a.uuidString, b.uuidString], live: [a, c])
    #expect(tabs.tabs == [c, a])
    #expect(tabs.split == nil)
}

@Test func openingAppendsOnceOrReplacesAndEndsTheSplit() {
    var tabs = TabsModel()
    let r1 = tabs.open(a)
    #expect(r1 == nil)
    tabs.open(b)
    tabs.open(a)
    #expect(tabs.tabs == [a, b])
    tabs.showSplit(SplitLayout(leftID: a, rightID: b))
    let r2 = tabs.open(c, replacing: a)
    #expect(r2 == a)
    #expect(tabs.tabs == [c, b])
    #expect(tabs.split == nil)
    // A replacement that isn't open (or is the document itself) appends instead.
    let r3 = tabs.open(d, replacing: a)
    #expect(r3 == nil)
    let r4 = tabs.open(d, replacing: d)
    #expect(r4 == nil)
    #expect(tabs.tabs == [c, b, d])
}

@Test func aLibrarySelectionReusesTheCurrentThenTheLastLibraryTabThenTheLastTab() {
    let tabs = TabsModel(tabs: [a, b, c])
    #expect(tabs.reusedTab(forOpening: d, current: b, lastLibraryTab: a) == b)
    #expect(tabs.reusedTab(forOpening: d, current: nil, lastLibraryTab: a) == a)
    #expect(tabs.reusedTab(forOpening: d, current: nil, lastLibraryTab: d) == c, "a library tab that closed since")
    #expect(tabs.reusedTab(forOpening: b, current: a, lastLibraryTab: nil) == nil, "already open: no reuse")
    #expect(TabsModel().reusedTab(forOpening: d, current: nil, lastLibraryTab: nil) == nil)
}

@Test func splitPanesPutTheRequestedDocumentOnTheRight() {
    let tabs = TabsModel(tabs: [a, b])
    // Another document is open: it stays left.
    #expect(tabs.splitPanes(opening: c, current: a, live: [a, b, c]).map { [$0.left, $0.right] } == [a, c])
    // The open document itself: it stays left and another tab joins it.
    #expect(tabs.splitPanes(opening: a, current: a, live: [a, b, c]).map { [$0.left, $0.right] } == [a, b])
    // Nothing open: another tab, then the requested one.
    #expect(tabs.splitPanes(opening: c, current: nil, live: [a, b, c]).map { [$0.left, $0.right] } == [a, c])
    // No tabs: another live notebook; none at all: no split.
    #expect(TabsModel().splitPanes(opening: a, current: nil, live: [b, a]).map { [$0.left, $0.right] } == [b, a])
    #expect(TabsModel().splitPanes(opening: a, current: nil, live: [a]) == nil)
}

@Test func showingASplitAddsMissingTabsAndClosingThePairRemovesBoth() {
    var tabs = TabsModel(tabs: [a])
    tabs.showSplit(SplitLayout(leftID: a, rightID: b))
    #expect(tabs.tabs == [a, b])
    tabs.open(c)
    tabs.showSplit(SplitLayout(leftID: a, rightID: b))
    #expect(tabs.tabs == [a, b, c])
    #expect(tabs.split != nil)
}

@Test func focusModeGivesTheSplitBackWithTheOpenSideActive() throws {
    var tabs = TabsModel(tabs: [a, b, c], split: SplitLayout(leftID: a, rightID: b, activeSide: .right, dividerFraction: 0.3))
    tabs.putSplitAwayForFocus()
    #expect(tabs.split == nil)
    #expect(tabs.onScreen(active: b) == [a, b], "the hidden side is still this window's: no other window opens it, a recording goes on")
    tabs.open(a)   // a link to the other side
    let back = try #require(tabs.splitAfterFocus(active: a))
    #expect(back.activeSide == .left && back.leftID == a && back.rightID == b)
    #expect(back.fraction(forTotalWidth: 2000) == 0.3)
    #expect(tabs.splitAfterFocus(active: nil) == nil)
    tabs.split = back
    #expect(tabs.splitInFocus == nil)
}

@Test func theSplitBehindFocusModeEndsWithEitherDocumentOrAnotherOne() {
    var focused = TabsModel(tabs: [a, b, c], split: SplitLayout(leftID: a, rightID: b, activeSide: .right))
    focused.putSplitAwayForFocus()

    var other = focused
    other.open(c)
    #expect(other.splitInFocus == nil && other.onScreen(active: c) == [c])

    var closed = focused
    let next = closed.close(b)
    #expect(next == a, "the other side takes the window, as in the split")
    #expect(closed.splitInFocus == nil)

    var trashed = focused
    #expect(trashed.successor(of: b, live: [a, c], opensNextTab: false) == a)
    trashed.prune(live: [a, c])
    #expect(trashed.splitInFocus == nil)
}

@Test func closingATabHandsOverToTheNextOneOrTheNewLast() {
    var tabs = TabsModel(tabs: [a, b, c])
    let r7 = tabs.close(b)
    #expect(r7 == c)
    let r8 = tabs.close(c)
    #expect(r8 == a)
    let r9 = tabs.close(a)
    #expect(r9 == nil)
    #expect(tabs.tabs.isEmpty)
}

@Test func movingATabClampsTheIndex() {
    var tabs = TabsModel(tabs: [a, b, c])
    tabs.move(a, to: 9)
    #expect(tabs.tabs == [b, c, a])
    tabs.move(a, to: -3)
    #expect(tabs.tabs == [a, b, c])
    tabs.move(d, to: 0)
    #expect(tabs.tabs == [a, b, c])
}

@Test func pruningClosesGoneTabsAndEndsASplitWithAPaneGone() {
    var tabs = TabsModel(tabs: [a, b, c])
    tabs.showSplit(SplitLayout(leftID: a, rightID: b))
    let r10 = tabs.prune(live: [a, b, c])
    #expect(!r10)
    #expect(tabs.split != nil)
    let r11 = tabs.prune(live: [a, c])
    #expect(r11)
    #expect(tabs.tabs == [a, c])
    #expect(tabs.split == nil)
}

@Test func aGoneDocumentHandsOverToItsSplitPartnerElseTheNextLiveTab() {
    var tabs = TabsModel(tabs: [a, b, c, d])
    #expect(tabs.successor(of: b, live: [a, b, c, d]) == b, "still live: it stays")
    #expect(tabs.successor(of: b, live: [a, c, d]) == c, "the tab that ends up in its place, as when closing it")
    #expect(tabs.successor(of: b, live: [a, d]) == d, "several gone at once")
    #expect(tabs.successor(of: d, live: [a, b, c]) == c, "it was last: the new last tab")
    #expect(tabs.successor(of: b, live: []) == nil, "nothing left: the library")
    #expect(TabsModel(tabs: [a]).successor(of: d, live: [a]) == a, "it had no tab")

    #expect(tabs.successor(of: b, live: [a, c, d], opensNextTab: false) == nil, "trashed on another device: the library")
    #expect(tabs.successor(of: b, live: [b], opensNextTab: false) == b)

    // The other pane is already on screen, so it stays there, wherever its tab is.
    tabs.showSplit(SplitLayout(leftID: a, rightID: c))
    #expect(tabs.successor(of: c, live: [a, b, d]) == a)
    #expect(tabs.successor(of: a, live: [b, c, d]) == c)
    #expect(tabs.successor(of: a, live: [b, c, d], opensNextTab: false) == c)
    #expect(tabs.successor(of: a, live: [b, d]) == b, "both panes gone")
}

/// Closing a tab and losing its notebook must open the same document next.
@Test func aGoneDocumentIsFollowedByTheSameTabAsAClosedOne() {
    let all = [a, b, c, d]
    for gone in all {
        var closed = TabsModel(tabs: all)
        let next = closed.close(gone)
        #expect(TabsModel(tabs: all).successor(of: gone, live: Set(all).subtracting([gone])) == next)
    }
}

/// THE-25: an import that ends after its notebook closed, a recording put away while it waited.
@Test func aMessageGoesToWhatIsOnScreen() {
    var tabs = TabsModel(tabs: [a, b, c])
    #expect(tabs.pane(for: a, active: a) == a)
    #expect(tabs.pane(for: a, active: b) == b, "its tab is in the background, or closed")
    #expect(tabs.pane(for: d, active: nil) == nil, "no document open: the library")
    tabs.showSplit(SplitLayout(leftID: a, rightID: b))
    #expect(tabs.pane(for: a, active: b) == a, "the other split pane is on screen too")
    #expect(tabs.pane(for: c, active: b) == b)
}

@Test func whatClosesAndWhatIsSaidWhenNotebooksAreInTheTrash() {
    let tabs = TabsModel(tabs: [a, b, c])
    func window(_ trashed: [TrashedInWindow.Notebook], waiting: Set<UUID> = [], live: Set<UUID>, active: UUID?) -> TrashedInWindow {
        TrashedInWindow(trashed, waiting: waiting, live: live, tabs: tabs, active: active)
    }
    func said(_ w: TrashedInWindow, recorded: Set<UUID> = []) -> [TrashedInWindow.Message] {
        w.messages(title: { $0 == a ? "A" : "B" }, recorded: recorded.contains)
    }
    let here = window([.init(id: a, decision: .close(trashedHere: true), isRecording: true)], live: [b, c], active: a)
    #expect(here.shown == b && here.closing == [a] && here.live == [b, c])
    #expect(said(here) == [.init(about: a, text: TrashRetention.closedNotice(title: "A", withRecording: false))])
    #expect(said(here, recorded: [a]) == [.init(about: a, text: TrashRetention.closedNotice(title: "A", withRecording: true))])

    let elsewhere = window([.init(id: a, decision: .close(trashedHere: false))], live: [b, c], active: a)
    #expect(elsewhere.shown == nil)

    let kept = window([.init(id: a, decision: .keep)], waiting: [a], live: [b, c], active: a)
    #expect(kept.shown == a && kept.live == [a, b, c] && said(kept).isEmpty && kept.waiting.isEmpty)

    // A stroke that lands brings it back, so only a recording is announced as about to close.
    let stroke = window([.init(id: a, decision: .wait)], live: [b, c], active: a)
    #expect(stroke.waiting == [a] && stroke.shown == a && said(stroke).isEmpty)

    let both = window([.init(id: a, decision: .close(trashedHere: true)), .init(id: b, decision: .close(trashedHere: true))], live: [c], active: a)
    #expect(both.shown == c)
    #expect(said(both, recorded: [b]).map(\.about) == [b], "one message, about the recording")
}

// MARK: Memory warnings (THE-43)

@Test func aMemoryWarningLetsGoOnlyHiddenEditorsThatHoldNothing() {
    var tabs = TabsModel(tabs: [a, b, c, d])
    #expect(tabs.releasable([a: [], b: [], c: .unsaved], active: a) == [b], "d has no editor, a is on screen, c isn't saved")
    #expect(tabs.releasable([a: [], b: []], active: nil) == [a, b], "the library is showing")
    tabs.showSplit(SplitLayout(leftID: a, rightID: b))
    #expect(tabs.releasable([a: [], b: [], c: []], active: a) == [c], "both panes are on screen")
    #expect(tabs.tabs == [a, b, c, d], "the tabs stay")
}

@Test(arguments: [EditorHolds.unsaved, .textDraft, .audio, .sheet, .message, .onScreen])
func anyOneHoldKeepsAHiddenEditor(hold: EditorHolds) {
    let tabs = TabsModel(tabs: [a, b])
    #expect(tabs.releasable([a: [], b: hold], active: a).isEmpty)
}
