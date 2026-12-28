import MarginCore
import SwiftUI

struct TagPickerView: View {
    let library: LibraryStore
    @State var selected: Set<UUID>
    let save: (Set<UUID>) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = ColorRGBA.inkBlue
    @State private var error: String?
    @FocusState private var editingName: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section("Choose tags") {
                    if library.tags.isEmpty { Text("Create a tag below to organize your notes.").foregroundStyle(DS.token.textSecondary) }
                    ForEach(library.tags) { tag in
                        TagChoice(tag: tag, selected: $selected)
                    }
                }
                Section("Create a tag") {
                    TextField("Tag name", text: $name).focused($editingName).submitLabel(.done).onSubmit { editingName = false }.accessibilityIdentifier("newTagName")
                    LabeledContent("Color") {
                        MPopUpButton(title: color.name) {
                            ForEach(ColorRGBA.covers, id: \.self) { choice in MMenuChoice(title: choice.name, chosen: choice == color) { color = choice } }
                        }.accessibilityLabel("Color").accessibilityValue(color.name)
                    }
                    Button("Create Tag", systemImage: "plus") {
                        editingName = false
                        do { let tag = try library.createTag(name: name.trimmingCharacters(in: .whitespacesAndNewlines), color: color); selected.insert(tag.id); name = ""; error = nil }
                        catch { self.error = error.localizedDescription }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("createTagButton")
                }
                if let error { Text(error).foregroundStyle(DS.token.accentRed) }
            }
            .mSheetPage("Tags", cancel: { dismiss() }, confirm: { if save(selected) { dismiss() } }, confirmIdentifier: "saveTagsButton")
        }.macSheetFrame(minWidth: 300, idealWidth: 480, minHeight: 420, idealHeight: 580)
    }
}

/// The tags of one document, or of several (T3a): a tap puts a tag on or takes it off, at once. Renaming, colours and
/// deleting are in the tag editor (`manage`), away from the everyday list (UX-035).
struct DocumentTagsSheet: View {
    let session: AppSession
    let ids: Set<UUID>
    /// Opens the tag editor; nil where there is none.
    let manage: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var editingName: Bool

    private var documents: [NotebookSummary] { ids.compactMap { session.library.summary($0) } }
    private var title: String {
        let documents = documents
        return documents.count == 1 ? "Tags for “\(documents[0].title)”" : "Tags for \(documents.count) documents"
    }

    var body: some View {
        let documents = documents
        let tags = TagEditorLogic.ordered(session.library.tags)
        NavigationStack {
            Form {
                Section {
                    if tags.isEmpty { Text("No tags yet. Type a name below to make the first one.").foregroundStyle(DS.token.textSecondary) }
                    ForEach(tags) { tag in
                        let count = documents.count { $0.tagIDs.contains(tag.id) }
                        TagChoice(tag: tag, selected: Binding(get: { count > 0 && count == documents.count ? [tag.id] : [] },
                                                              set: { set(tag.id, on: $0.contains(tag.id)) }), partly: count > 0 && count < documents.count)
                    }
                }
                Section {
                    HStack {
                        TextField("New tag", text: $name).focused($editingName).submitLabel(.done).onSubmit { addNew() }
                            .accessibilityIdentifier("newTagName")
                        Button("Add") { addNew() }.foregroundStyle(DS.token.accentBlue)
                            .disabled(TagEditorLogic.trim(name).isEmpty).accessibilityIdentifier("createTagButton")
                    }
                }
                if let manage {
                    Section {
                        Button("Manage Tags…", systemImage: "tag") { if addNew() { manage() } }.accessibilityIdentifier("manageTagsButton")
                    } footer: { Text("Rename, recolor or delete tags for the whole library.").mText(.caption).foregroundStyle(DS.token.textSecondary) }
                }
            }
            .mSheetPage(title, confirm: { if addNew() { dismiss() } }, confirmIdentifier: "saveTagsButton")
        }
        .macSheetFrame(minWidth: 300, idealWidth: 420, minHeight: 360, idealHeight: 520)
        .accessibilityIdentifier("documentTagsSheet")
    }

    private func set(_ tag: UUID, on: Bool) {
        session.perform {
            try session.library.setTag(tag, on: on, for: ids)
        }
    }

    /// Makes the tag that was typed, if any, and puts it on the documents. A name that exists means that tag.
    @discardableResult private func addNew() -> Bool {
        guard !TagEditorLogic.trim(name).isEmpty else { return true }
        do {
            let tag = try session.library.createOrFindTag(name: name, color: TagPalette.next(after: session.library.tags)).tag
            try session.library.setTag(tag.id, on: true, for: ids)
            name = ""
            return true
        } catch {
            session.errorMessage = error.localizedDescription
            return false
        }
    }
}

private struct TagChoice: View {
    let tag: Tag
    @Binding var selected: Set<UUID>
    /// Only some of the documents have it.
    var partly = false
    var body: some View {
        Button {
            if selected.contains(tag.id) { selected.remove(tag.id) } else { selected.insert(tag.id) }
        } label: {
            HStack {
                Label { Text(tag.name).foregroundStyle(DS.token.textPrimary) } icon: { Image(systemName: "tag.fill").foregroundStyle(TagPalette.color(for: tag).swiftUIColor) }
                Spacer()
                Image(systemName: selected.contains(tag.id) ? "checkmark.circle.fill" : partly ? "minus.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(tag.id) || partly ? DS.token.accentBlue : DS.token.textSecondary)
                    .accessibilityHidden(true)   // the selected trait says it
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("tagToggle_\(tag.name)")
            .accessibilityAddTraits(selected.contains(tag.id) ? .isSelected : [])
            .accessibilityValue(partly ? "On some of them" : "")
    }
}

/// What a tag or a smart folder finds: documents, drawn by the library page (`documents`) with its own cards, menu and
/// Select, then single pages.
struct LibraryMatchesView<Documents: View>: View {
    let session: AppSession
    let query: LibraryQuery
    /// The library's: "Select all" picks from these.
    @Binding var matches: LibraryMatches?
    @ViewBuilder let documents: ([NotebookSummary]) -> Documents
    @State private var error: String?
    // Observe changes to open documents too: query APIs overlay their unsaved metadata.
    private struct ResultsKey: Equatable {
        let query: LibraryQuery
        let contentVersion: UInt64
        let searchRevision: Int
    }
    private var refreshKey: ResultsKey { ResultsKey(query: query, contentVersion: session.library.contentVersion, searchRevision: session.shared.search.revision) }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let error { WSEmpty(symbol: "exclamationmark.triangle", title: "These notes can't be shown", message: error) }
            else if let matches {
                if matches.needsNewerApp {
                    WSEmpty(symbol: "arrow.up.app", title: "A newer Margin is needed", message: "Update Margin to see this smart folder. It uses a newer kind of rule.")
                } else if matches.notebooks.isEmpty && matches.pages.isEmpty && !query.texts.isEmpty && session.shared.search.isIndexing {
                    ProgressView("Finding notes…").frame(maxWidth: .infinity)   // pages not read yet may match
                } else if matches.notebooks.isEmpty && matches.pages.isEmpty {
                    WSEmpty(symbol: "line.3.horizontal.decrease", title: "No matching notes", message: "Notes appear here when they match these rules.")
                } else {
                    if !matches.notebooks.isEmpty {
                        MSectionTitle(title: "Documents")
                        documents(matches.notebooks)
                    }
                    if !matches.pages.isEmpty {
                        MSectionTitle(title: "Pages")
                        LazyVStack(spacing: 20) { ForEach(matches.pages, id: \.pageID) { page in
                            Button { session.openFromLibrary(page.notebookID, page: page.pageID) } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "doc.text").font(.system(size: 18)).foregroundStyle(DS.token.accentBlue).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(session.library.summary(page.notebookID)?.title ?? "Notebook").mText(.bodyMedium).foregroundStyle(DS.token.textPrimary)
                                        Text("Page \(page.pageIndex + 1)").mText(.callout).foregroundStyle(DS.token.textSecondary)
                                    }
                                    Spacer(); Image(systemName: "chevron.right").foregroundStyle(DS.token.textTertiary).accessibilityHidden(true)
                                }.padding(16).wsCard(fill: DS.token.surfaceRaised)
                            }.buttonStyle(.plain).accessibilityIdentifier("matchedPage_\(page.pageIndex + 1)")
                        } }
                    }
                }
            } else { ProgressView("Finding notes…").frame(maxWidth: .infinity) }
        }
            .onAppear { matches = nil }   // the page before this one may have left its own
            .task(id: refreshKey) {
                do {
                    let texts = try await session.shared.search.matchingPages(for: query)
                    try Task.checkCancellation()
                    // Evaluating against the current summaries keeps tags and other unsaved edits visible.
                    let current = try session.library.matches(LibraryQuery(rules: [])).notebooks
                    matches = LibraryQueryEvaluator.evaluate(query, summaries: current,
                        folders: session.library.folders, liveTagIDs: Set(session.library.tags.map(\.id)), now: .now) { texts[$0] }
                    error = nil
                } catch is CancellationError {} catch { self.error = error.localizedDescription }
            }
    }
}

/// A form row is UI state only; the saved value is the existing QueryRule model.
private struct RuleDraft: Identifiable {
    enum Kind: String, CaseIterable { case tags = "Tags", folder = "Folder", favorite = "Favorite", modified = "Modified", created = "Created", pdf = "PDF", text = "Text" }
    let id = UUID()
    var kind: Kind = .tags
    var tags: Set<UUID> = []
    var all = false
    var folderID: UUID?
    var flag = true
    var subfolders = true
    var relative = true
    var days = 30
    var from = Date.now.addingTimeInterval(-30 * 86400)
    var to = Date.now
    var hasFrom = true
    var hasTo = false
    var text = ""
    var value: QueryRule? {
        switch kind {
        case .tags: return tags.isEmpty ? nil : all ? .tagsAll(tags) : .tagsAny(tags)
        case .folder: return folderID.map { .folder($0, includeSubfolders: subfolders) }
        case .favorite: return .favorite(flag)
        case .modified: return .modified(dateRange)
        case .created: return .created(dateRange)
        case .pdf: return .hasPDF(flag)
        case .text: return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .text(text)
        }
    }
    private var dateRange: DateRange { relative ? DateRange(to: hasTo ? to : nil, lastDays: days) : DateRange(from: hasFrom ? from : nil, to: hasTo ? to : nil) }
    init(kind: Kind = .tags) { self.kind = kind }
    init(_ rule: QueryRule) {
        switch rule {
        case .tagsAny(let ids): kind = .tags; tags = ids
        case .tagsAll(let ids): kind = .tags; tags = ids; all = true
        case .folder(let id, let sub): kind = .folder; folderID = id; subfolders = sub
        case .favorite(let flag): kind = .favorite; self.flag = flag
        case .hasPDF(let flag): kind = .pdf; self.flag = flag
        case .text(let text): kind = .text; self.text = text
        case .modified(let range): kind = .modified; setRange(range)
        case .created(let range): kind = .created; setRange(range)
        case .unknown: break // Unknown queries are not editable by this build.
        }
    }
    private mutating func setRange(_ range: DateRange) {
        relative = range.lastDays != nil; days = range.lastDays ?? 30
        hasFrom = range.from != nil; hasTo = range.to != nil
        from = range.from ?? .now; to = range.to ?? .now
    }
}

struct SmartFolderEditor: View {
    let session: AppSession
    let folder: SmartFolder?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var rules: [RuleDraft]
    @State private var error: String?
    @FocusState private var editingName: Bool
    @State private var choosingRule = false
    init(session: AppSession, folder: SmartFolder? = nil) {
        self.session = session; self.folder = folder
        _name = State(initialValue: folder?.name ?? "")
        _rules = State(initialValue: folder?.query.rules.map(RuleDraft.init) ?? [])
    }
    private var unknown: Bool { folder?.query.hasUnknownRules == true }
    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Smart folder name", text: $name).focused($editingName).submitLabel(.done).onSubmit { editingName = false }.accessibilityIdentifier("smartFolderName") }
                if unknown { Text("Update Margin to change this smart folder. It uses a newer kind of rule, which is kept.") }
                else {
                    Section { Text("Shows what matches every rule. With a tag rule, single pages too.").mText(.callout).foregroundStyle(DS.token.textSecondary) }
                    ForEach($rules) { $rule in
                        Section {
                            RuleEditor(rule: $rule, library: session.library)
                            Button("Remove Rule", role: .destructive) { rules.removeAll { $0.id == rule.id } }
                                .accessibilityLabel("Remove \(rule.kind.rawValue) rule")
                        }
                    }
                    Section {
                        Button("Add Rule", systemImage: "plus") { editingName = false; choosingRule = true }
                            .accessibilityIdentifier("addSmartRuleButton")
                            .confirmationDialog("Add Rule", isPresented: $choosingRule, titleVisibility: .visible) {
                                ForEach(RuleDraft.Kind.allCases, id: \.self) { kind in
                                    Button(kind.rawValue) { rules.append(RuleDraft(kind: kind)) }
                                }
                            }
                    }
                }
                if let error { Text(error).foregroundStyle(DS.token.accentRed) }
            }.mSheetPage(folder == nil ? "New Smart Folder" : "Edit Smart Folder", cancel: { dismiss() }, confirmTitle: "Save",
                          confirmDisabled: !canSave, confirm: save, confirmIdentifier: "saveSmartFolderButton")
        }.macSheetFrame(minWidth: 300, idealWidth: 540, minHeight: 480, idealHeight: 720)
    }

    private var canSave: Bool {
        !(unknown || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rules.contains { $0.value == nil || (!$0.relative && $0.hasFrom && $0.hasTo && $0.from > $0.to) || $0.text.count > 1024 })
    }

    private func save() {
        do {
            let query = LibraryQuery(rules: rules.compactMap(\.value))
            if let folder { try session.library.updateSmartFolder(folder.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), query: query) }
            else { try session.library.createSmartFolder(name: name.trimmingCharacters(in: .whitespacesAndNewlines), query: query) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct RuleEditor: View {
    @Binding var rule: RuleDraft
    let library: LibraryStore
    var body: some View {
        Text(rule.kind.rawValue).mText(.headline)
        switch rule.kind {
        case .tags:
            Toggle("Must have all of them", isOn: $rule.all)
            if library.tags.isEmpty { Text("No tags yet. Add one from a document's menu first.").foregroundStyle(DS.token.textSecondary) }
            ForEach(library.tags) { tag in
                TagChoice(tag: tag, selected: $rule.tags)
            }
        case .folder:
            let chosen = library.folders.first { $0.id == rule.folderID }?.name ?? "Choose a folder"
            LabeledContent("Folder") {
                MPopUpButton(title: chosen) {
                    MMenuChoice(title: "Choose a folder", chosen: rule.folderID == nil) { rule.folderID = nil }
                    ForEach(library.folders) { folder in MMenuChoice(title: folder.name, chosen: folder.id == rule.folderID) { rule.folderID = folder.id } }
                }.accessibilityLabel("Folder").accessibilityValue(chosen)
            }
            Toggle("Include subfolders", isOn: $rule.subfolders)
        case .favorite: Toggle("Is a favorite", isOn: $rule.flag).accessibilityIdentifier("smartFavoriteToggle")
        case .pdf: Toggle("Contains PDF pages", isOn: $rule.flag)
        case .text: TextField("Text to find", text: $rule.text)
        case .modified, .created:
            Toggle("Count back from today", isOn: $rule.relative)
            if rule.relative { Stepper(rule.days == 1 ? "Last day" : "Last \(rule.days) days", value: $rule.days, in: 1...3650) }
            else {
                Toggle("Start date", isOn: $rule.hasFrom)
                if rule.hasFrom { DatePicker("From", selection: $rule.from, displayedComponents: .date) }
            }
            Toggle("End date", isOn: $rule.hasTo)
            if rule.hasTo { DatePicker("Through", selection: $rule.to, displayedComponents: [.date, .hourAndMinute]) }
        }
    }
}
