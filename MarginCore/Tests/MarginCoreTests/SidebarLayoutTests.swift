import Testing
@testable import MarginCore

/// The sidebar's saved layout (THE-138).
struct SidebarLayoutTests {
    @Test func everythingShowsAtFirst() {
        #expect(SidebarLayout("").shown == SidebarItem.allCases)
        #expect(SidebarLayout("").more.isEmpty)
        #expect(SidebarLayout(SidebarLayout.defaultValue) == SidebarLayout(""))
    }

    @Test func hiddenItemsGoUnderMoreAndTheChoiceIsRemembered() {
        let layout = SidebarLayout("+tags,-recents,+folders,-trash")
        #expect(layout.shown == [.tags, .folders, .favorites, .smartFolders])
        #expect(layout.more == [.recents, .trash])
        #expect(SidebarLayout(layout.stored) == layout)
    }

    @Test func allHiddenLeavesOnlyMore() {
        let layout = SidebarLayout(ToggleList.encode(SidebarItem.allCases, enabled: []))
        #expect(layout.shown.isEmpty && layout.more == SidebarItem.allCases)
    }
}
