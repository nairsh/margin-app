import MarginCore
import SwiftUI

// V3.5 library controls shared by the iPad library and the Mac library header (phase 4a, phase P8b). The type
// filter rule (coverage report, correction 5): an "All types" pop-up sits with the page's own actions and filters
// every section of the current view. The sort rules live in MarginCore `LibrarySort.swift`.

/// Figma: V3.5/PopUpButton `146:166653` (Mac `146:166652`, iPad `146:166648`), the "All types" pop-up. Filters every
/// section of the current view. A non-default choice shows its name on `control/selected` (`isFiltered`). Notes and
/// Boards join when those document types exist (owner decision 1).
struct MTypeFilterPopUp: View {
    @Binding var filter: String

    static func title(for filter: String) -> String {
        switch filter {
        case "pdf": "PDFs"
        case "notes": "Notebooks"
        default: "All types"
        }
    }

    static func choices(_ filter: Binding<String>) -> some View {
        ForEach(["all", "notes", "pdf"], id: \.self) { kind in
            MMenuChoice(title: title(for: kind), preview: kind == "all" ? AnyView(Image(systemName: "square.stack").frame(width: 18)) : AnyView(MDocIcon(pdf: kind == "pdf", size: 16).frame(width: 18)),
                        chosen: filter.wrappedValue == kind) { filter.wrappedValue = kind }
        }
    }

    var body: some View {
        MPopUpButton(title: Self.title(for: filter), isFiltered: filter != "all") {
            Self.choices($filter)
        }
        .accessibilityLabel("Type filter").accessibilityValue(Self.title(for: filter))
        .accessibilityIdentifier("libraryFilterButton")
    }
}

/// The sort choices (`modified`, `created`, `name`) and their direction (`newestFirst`: newest / oldest first for
/// dates, A–Z / Z–A for names), for the iPad and Mac library header sort menus. The stored values are the iPad's
/// `MarginLibrarySort` and `MarginLibraryNewestFirst` keys; the ordering rules are `LibraryOrdering` (MarginCore).
enum LibrarySortMenuStyle {
    /// "Date Modified / Date Created / Name", then the order, the current ones checked: the iPad folder header.
    case choices
    /// Plain buttons (Date Modified, Date Created, Name): the iPhone menu.
    case buttons
    /// The Mac header's Sort tool button: the current sort with its direction ticked, the same reversed, the rest.
    case toggle
}

@ViewBuilder func librarySortMenuItems(sort: Binding<String>, newestFirst: Binding<Bool>, style: LibrarySortMenuStyle = .choices) -> some View {
    switch style {
    case .choices:
        let current = LibrarySort(stored: sort.wrappedValue).menuOrderItem
        MMenuChoice(title: "Date Modified", chosen: current == .modified) { sort.wrappedValue = "modified" }.accessibilityIdentifier("sortModified")
        MMenuChoice(title: "Date Created", chosen: current == .created) { sort.wrappedValue = "created" }.accessibilityIdentifier("sortCreated")
        MMenuChoice(title: "Name", chosen: current == .name) { sort.wrappedValue = "name" }.accessibilityIdentifier("sortName")
        Divider()
        ForEach([true, false], id: \.self) { newest in
            MMenuChoice(title: librarySortOrderTitle(sort: sort.wrappedValue, newestFirst: newest), chosen: newestFirst.wrappedValue == newest) {
                newestFirst.wrappedValue = newest
            }
        }
    case .buttons:
        Button("Date Modified") { sort.wrappedValue = "modified" }.accessibilityIdentifier("sortModified")
        Button("Date Created") { sort.wrappedValue = "created" }.accessibilityIdentifier("sortCreated")
        Button("Name") { sort.wrappedValue = "name" }.accessibilityIdentifier("sortName")
    case .toggle:
        librarySortToggleItems(sort: sort, newestFirst: newestFirst)
    }
}

@ViewBuilder private func librarySortToggleItems(sort: Binding<String>, newestFirst: Binding<Bool>) -> some View {
    let current = LibrarySort(stored: sort.wrappedValue).menuOrderItem
    MMenuChoice(title: librarySortMenuTitle(sort: sort.wrappedValue, newestFirst: newestFirst.wrappedValue), chosen: true) {
        newestFirst.wrappedValue.toggle()
    }
    Button(librarySortMenuTitle(sort: sort.wrappedValue, newestFirst: !newestFirst.wrappedValue)) { newestFirst.wrappedValue.toggle() }
    Divider()
    ForEach(LibrarySort.menuOrder.filter { $0 != current }, id: \.self) { option in
        // A new sort starts in its natural direction: newest first for dates, A to Z for names.
        Button(option.title) { sort.wrappedValue = option.rawValue; newestFirst.wrappedValue = true }
    }
}

/// "Name, A to Z", "Date Modified, Newest First", …
func librarySortMenuTitle(sort: String, newestFirst: Bool) -> String {
    "\(LibrarySort(stored: sort).menuOrderItem.title), \(librarySortOrderTitle(sort: sort, newestFirst: newestFirst))"
}

func librarySortOrderTitle(sort: String, newestFirst: Bool) -> String {
    if sort == "name" { return newestFirst ? "A to Z" : "Z to A" }
    return newestFirst ? "Newest First" : "Oldest First"
}

extension LibrarySort {
    /// The sort menu offers these three; Kind and Pages sort through the Mac folder list columns.
    var menuOrderItem: LibrarySort {
        switch self {
        case .created: .created
        case .name: .name
        default: .modified
        }
    }
}
