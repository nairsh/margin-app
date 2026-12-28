import MarginCore
import SwiftUI

/// Phase 4b: T3a "Select several", T3b "Move to folder" and N14 "Recently Deleted" on the iPad and Mac workspace.
extension LibraryView {
    // MARK: T3a selection

    /// The documents "Select all" picks: what the current page shows.
    var selectableDocs: [NotebookSummary] {
        if savedQuery != nil { return matches?.notebooks ?? [] }
        if page.isCollection { return notebooks }
        if shownFolder != nil { return notebooks.filter(filteredByKind) }
        return homeNotebooks.filter(filteredByKind)
    }

    func toggleSelected(_ id: UUID) {
        if selectedDocs.contains(id) { selectedDocs.remove(id) } else { selectedDocs.insert(id) }
    }

    func endSelection() {
        selecting = false
        selectedDocs = []
    }

    /// Starts selecting: the same button on every page's header and in the Mac's title bar.
    func selectToolButton(size: MToolButton.Size? = nil) -> some View {
        MToolButton(symbol: "checkmark.circle", label: "Select", size: size) { selecting = true }
            .accessibilityIdentifier("selectButton")
    }

    /// Figma T3a: "3 selected", Select all and Done. Where the Mac has its title bar (frames M3, M8) Select all is a
    /// button too, and the bar sets the count in its own text size.
    func selectionControls(_ countStyle: MTextStyle = .callout) -> some View {
        let all = Set(selectableDocs.map(\.id))
        let allSelected = !all.isEmpty && all.isSubset(of: selectedDocs)
        #if os(macOS)
        let onTitleBarPage = showsMacLibraryTitleBar
        #else
        let onTitleBarPage = false
        #endif
        let count = Text("\(selectedDocs.count) selected")
        let label = (onTitleBarPage ? count.monospacedDigit() : count).mText(countStyle).foregroundStyle(DS.token.textSecondary)
            .accessibilityIdentifier("selectionCount")
            .accessibilityAddTraits(.isHeader)
        let buttons = HStack(spacing: 8) {
            Button(allSelected ? "Deselect all" : "Select all") { selectedDocs = allSelected ? [] : all }
                .buttonStyle(onTitleBarPage ? .mSecondary : .mPlain).accessibilityIdentifier("selectAllButton")
            Button("Done", action: endSelection)
                .buttonStyle(.mSecondary).accessibilityIdentifier("selectDoneButton")
        }
        return Group {
            if compact {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { label; buttons }
                    VStack(alignment: .leading, spacing: 4) { label; buttons }   // large text
                }
            } else {
                HStack(spacing: 8) { label; buttons }
            }
        }
    }

    /// The bottom ActionBar while selecting (Figma T3a; Restore in Recently Deleted).
    @ViewBuilder var selectionActionBar: some View {
        if selecting {
            let ids = selectedDocs
            let some = !ids.isEmpty
            let items: [MActionBar.Item] = location == .trash ? [
                .init(id: "restore", title: "Restore", symbol: "arrow.uturn.backward", enabled: some) {
                    session.restore(ids)
                    endSelection()
                },
                .init(id: "deleteForever", title: "Delete", symbol: "trash", destructive: true, enabled: some) { deletion = .documents(ids) }
            ] : [
                .init(id: "move", title: "Move", symbol: "folder", enabled: some) { sheet = .folders(.move(ids)) },
                .init(id: "tag", title: "Tag", symbol: "tag", enabled: some, menu: { AnyView(tagMenu(ids)) }),
                .init(id: "duplicate", title: "Duplicate", symbol: "plus.square.on.square", enabled: some) {
                    session.perform { for id in ids { _ = try session.library.duplicateNotebook(id) } }
                    endSelection()
                },
                .init(id: "export", title: "Export", symbol: "square.and.arrow.up", enabled: ids.count == 1) {
                    sheet = session.library.notebooks.first { ids.contains($0.id) }.map(LibrarySheet.export)
                },
                .init(id: "favorite", title: "Favorite", symbol: "star", enabled: some) {
                    session.perform { try session.library.toggleFavorite(ids) }
                },
                .init(id: "delete", title: "Delete", symbol: "trash", destructive: true, enabled: some) {
                    session.moveToRecentlyDeleted(ids)
                    endSelection()
                }
            ]
            MActionBar(items: items)
                .padding(.bottom, 20)
                .transition(DS.motion.slide(.bottom))
        }
    }

    /// Tag: every tag, checked when all selected documents have it; choosing one adds it to all (or takes it off all).
    @ViewBuilder func tagMenu(_ ids: Set<UUID>) -> some View {
        let chosen = session.library.notebooks.filter { ids.contains($0.id) }
        ForEach(session.library.tags) { tag in
            let all = !chosen.isEmpty && chosen.allSatisfy { $0.tagIDs.contains(tag.id) }
            MMenuChoice(title: tag.name, chosen: all) { session.perform { try session.library.toggleTag(tag.id, on: ids) } }
        }
        Divider()
        Button("Edit Tags…", systemImage: "tag") { sheet = .tags(ids) }   // also the way to a first tag
    }

    // MARK: N14 Recently Deleted

    /// Figma N14 `136:42966`: 30-day retention, selection, expiry labels, and Restore.
    @ViewBuilder var trashPage: some View {
        let docs = notebooks
        pageHeaderRow(stacked: compact) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Recently Deleted").mText(.titleLarge).foregroundStyle(DS.token.textPrimary).accessibilityAddTraits(.isHeader)
                Text("Items are deleted permanently after \(TrashRetention.days) days.").mText(.footnote).foregroundStyle(DS.token.textSecondary)
            }
        } trailing: {
            if selecting {
                selectionControls()
            } else if !docs.isEmpty {
                HStack(spacing: 6) {
                    if compact { sortMenu }
                    Button("Delete All…") { deletion = .documents(Set(docs.map(\.id))) }
                        .buttonStyle(.mSecondary).fixedSize().accessibilityIdentifier("deleteAllButton")
                    selectToolButton()
                }
            }
        }
        .frame(minHeight: 44)
        if docs.isEmpty {
            WSEmpty(symbol: "trash", title: "Nothing deleted", message: "Documents you delete show up here.")
                .containerRelativeFrame(.vertical, alignment: .center) { height, _ in max(250, height - 160) }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(docs.enumerated()), id: \.element.id) { index, notebook in
                    trashRow(notebook).transition(DS.motion.fade)
                    if index < docs.count - 1 { DS.token.borderSeparator.frame(height: 1) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.workspace.cardRadius))   // a row that goes stays inside the card
            .wsCard(fill: DS.token.surfaceRaised)
        }
    }

    @ViewBuilder private func trashRow(_ notebook: NotebookSummary) -> some View {
        let deletedAt = notebook.deletedAt ?? notebook.modifiedAt
        let left = TrashRetention.daysLeft(deletedAt: deletedAt)
        let from = session.library.primaryFolder(in: notebook.folderIDs)?.name ?? "Home"
        let selected = selectedDocs.contains(notebook.id)
        let content = HStack(spacing: 14) {
            if selecting { MSelectBadge(selected: selected) }
            MPageSheet(summary: notebook, session: session).frame(width: 42, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    MDocIcon(pdf: notebook.hasPDF).foregroundStyle(DS.token.textSecondary)
                    Text(notebook.title).mText(.bodyMedium).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                }
                Text("From \(from) · Deleted \(TrashRetention.ago(deletedAt: deletedAt))").mText(.caption)
                    .foregroundStyle(DS.token.textSecondary).lineLimit(1)
                Text(left == 1 ? "1 day left" : "\(left) days left").mText(.caption)
                    .foregroundStyle(left <= 4 ? DS.token.accentRed : DS.token.textSecondary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        let label = "\(notebook.title), from \(from), deleted \(TrashRetention.ago(deletedAt: deletedAt)), \(left == 1 ? "1 day" : "\(left) days") left"
        if selecting {
            Button { toggleSelected(notebook.id) } label: { content }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("notebookTile_\(notebook.title)")
        } else {
            // VoiceOver reading order: the document (title, folder, deleted when, days left), then its actions.
            let row = compact ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            row {
                content.accessibilityElement(children: .ignore).accessibilityLabel(label)
                    .accessibilityIdentifier("notebookTile_\(notebook.title)")
                    .accessibilityHint("Double-tap for actions")
                    .contextMenu { notebookMenu(notebook) }
                Button("Restore") { session.restore([notebook.id]) }
                    .buttonStyle(.mSecondary)
                    .accessibilityLabel("Restore \(notebook.title)").accessibilityIdentifier("restoreButton_\(notebook.title)")
                    .padding(.trailing, 14).padding(.bottom, compact ? 10 : 0)
            }
        }
    }
}
