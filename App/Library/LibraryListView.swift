#if os(macOS)
import MarginCore
import SwiftUI

// Figma: 3.5·M8 · Mac — Folder (list view) + right-click menu `140:15832` (header `140:15894`, rows `140:15905`).
// The Mac folder page in List mode: a SwiftUI `Table` with the frame's columns (Name, Kind, Pages, Modified, Tags)
// plus Created next to Modified so the Date created sort has a heading to click. The sort is the library's own
// (`MarginLibrarySort`, `MarginLibraryNewestFirst`). Only documents are listed; the folder page shows subfolders
// above, as cards. Right-click on a document is its context menu (`CommandMenus.documentCard`) with Open in New Tab in
// front. A click selects a row, a double-click or Return opens it (the Mac list convention).

struct MacFolderListView<RowMenu: View>: View {
    let session: AppSession
    /// In the library's sort order.
    let notebooks: [NotebookSummary]
    @Binding var sort: String
    @Binding var newestFirst: Bool
    @ViewBuilder let menu: (NotebookSummary) -> RowMenu
    @State private var selection: Set<UUID> = []

    var body: some View {
        Table(notebooks, selection: $selection, sortOrder: tableSort) {
            TableColumn("Name", value: \.title, content: nameCell)
                .width(min: 180, ideal: 380)
            TableColumn("Kind", value: \.kindName) { textCell($0.kindName, $0) }
                .width(min: 70, ideal: 110, max: 150)
            TableColumn("Pages", value: \.pageCount) { textCell("\($0.pageCount)", $0).monospacedDigit() }
                .width(min: 50, ideal: 70, max: 100)
            TableColumn("Modified", value: \.modifiedAt) { textCell(RecencyLabel.dated($0.modifiedAt), $0) }
                .width(min: 100, ideal: 150, max: 200)
            TableColumn("Created", value: \.createdAt) { textCell(RecencyLabel.dated($0.createdAt), $0) }
                .width(min: 100, ideal: 140, max: 200)
            TableColumn("Tags", content: tagsCell)
                .width(min: 50, ideal: 90, max: 130)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        // The folder page scrolls as a whole (`libraryPage`), so the table is given the height its rows need
        // (30 pt header + 32 pt rows, the list header in the frame is 30); inside the ScrollView a Table would
        // otherwise collapse to nothing. Short folders keep some list area.
        .frame(height: max(160, 30 + CGFloat(notebooks.count) * 32))
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let notebook = notebooks.first(where: { $0.id == ids.first }) {
                Button("Open in New Tab", systemImage: "plus.rectangle.on.rectangle") { session.open(notebook.id) }
                Divider()
                menu(notebook)
            }
        } primaryAction: { ids in
            if let id = ids.first { session.openFromLibrary(id) }
        }
        .accessibilityIdentifier("macFolderList")
    }

    // MARK: Sort

    /// The library's sort as the table's, both ways: a click on a heading changes the saved sort.
    private var tableSort: Binding<[KeyPathComparator<NotebookSummary>]> {
        Binding {
            [Self.comparator(LibrarySort(stored: sort), newestFirst: newestFirst)]
        } set: { comparators in
            guard let clicked = comparators.first,
                  let column = LibrarySort.allCases.first(where: { Self.comparator($0, newestFirst: true).keyPath == clicked.keyPath }) else { return }
            sort = column.rawValue
            newestFirst = clicked.order == Self.comparator(column, newestFirst: true).order
        }
    }

    /// `newestFirst` is A–Z for Name and Kind, and newest or most first for the others (the iPad's rule).
    private static func comparator(_ sort: LibrarySort, newestFirst: Bool) -> KeyPathComparator<NotebookSummary> {
        switch sort {
        case .name: KeyPathComparator(\.title, order: newestFirst ? .forward : .reverse)
        case .kind: KeyPathComparator(\.kindName, order: newestFirst ? .forward : .reverse)
        case .pages: KeyPathComparator(\.pageCount, order: newestFirst ? .reverse : .forward)
        case .created: KeyPathComparator(\.createdAt, order: newestFirst ? .reverse : .forward)
        case .modified: KeyPathComparator(\.modifiedAt, order: newestFirst ? .reverse : .forward)
        }
    }

    // MARK: Cells

    private func tags(_ notebook: NotebookSummary) -> [Tag] {
        session.library.tags.filter { notebook.tagIDs.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func badges(_ tags: ArraySlice<Tag>) -> some View {
        ForEach(tags) { tag in
            MTagBadge(color: (tag.color ?? .inkBlue).swiftUIColor, content: .letter(tag.name), size: 16)
        }
    }

    private func nameCell(_ notebook: NotebookSummary) -> some View {
        let tags = tags(notebook)
        var spoken = [notebook.title, notebook.kindName, notebook.pagesText, "modified \(RecencyLabel.dated(notebook.modifiedAt))"]
        if notebook.isFavorite { spoken.append("favorite") }
        if !tags.isEmpty { spoken.append("tags \(tags.map(\.name).joined(separator: ", "))") }
        return HStack(spacing: 6) {
            MDocIcon(pdf: notebook.hasPDF).foregroundStyle(DS.token.textSecondary)
            Text(notebook.title).mText(.callout).foregroundStyle(DS.token.textPrimary).lineLimit(1).truncationMode(.middle)
            if notebook.isFavorite {
                Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(DS.workspace.star)
            }
            HStack(spacing: 4) { badges(tags.prefix(3)) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
        .allowsHitTesting(false)   // the table owns the click
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken.joined(separator: ", "))
        .accessibilityHint("Opens the document.")
        .accessibilityIdentifier("listRow_\(notebook.title)")
    }

    private func textCell(_ text: String, _ notebook: NotebookSummary) -> some View {
        Text(text).mText(.callout).lineLimit(1)
            .foregroundStyle(selection.contains(notebook.id) ? DS.token.textOnAccent : DS.token.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
    }

    private func tagsCell(_ notebook: NotebookSummary) -> some View {
        let tags = tags(notebook)
        return HStack(spacing: 6) { badges(tags.prefix(4)) }
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tags.isEmpty ? "No tags" : "tags \(tags.map(\.name).joined(separator: ", "))")
    }
}

extension LibraryView {
    /// Frame M8: the folder page in List mode on the Mac. Folders keep their section above (so subfolders stay reachable,
    /// as folder cards); the documents are the sortable list with the frame's columns.
    @ViewBuilder func folderPageList(_ folder: Folder, docs: [NotebookSummary]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            folderPath(folder).padding(.bottom, 14)
            if !folders.isEmpty {
                MSectionTitle(title: "Folders", style: .headlineSmall).padding(.bottom, 10)
                folderCards(folders)
                MSectionTitle(title: "Documents", style: .headlineSmall).padding(.top, 26).padding(.bottom, 10)
            }
            if docs.isEmpty {
                LibraryEmpty(library: session.library, title: filter == "all" ? "No documents yet" : "Nothing of this type here",
                             message: "Create a notebook here, or drag documents and PDFs into this folder.", symbol: "doc.text")
                    .padding(.top, 40)
            } else {
                MacFolderListView(session: session, notebooks: docs, sort: $sort, newestFirst: $newestFirst, menu: notebookMenu)
            }
        }
    }
}
#endif
