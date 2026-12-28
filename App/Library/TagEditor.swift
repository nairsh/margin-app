import MarginCore
import SwiftUI

// Figma: 137:65577 (✓ 3.5·T1 "Tags sheet", iPad page 134:1396). Base components inside it: TagBadge 31:26181,
// TextField 32:3933, SectionLabel 32:3935, Button 32:3919, SearchField 81:4771.
//
// The V3.5 tag editor: a 720 × 520 pt sheet in two columns — the tag list on `surface/window` (every
// tag with its document count) and the edit column on `surface/raised`:
// preview, name field, nine colours, and Delete tag with the count of documents. Changes save as they are made
// (rename, merge, recolour, delete); Done closes. It is about the library's tags only: a document's tags are
// `DocumentTagsSheet` (UX-035). Rules: MarginCore `TagEditorLogic`, `TagPalette`; store actions: `LibraryStore+TagEditor.swift`.

/// Figma: 137:65578 "Tag list" — the left column of the T1 sheet.
struct MTagEditorList: View {
    let model: TagEditorModel
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MSectionTitle(title: "Tags")
                .padding(.leading, 8).padding(.top, 18).padding(.bottom, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // Figma: 137:65581 "Tag/Exam": a 36 pt row, 20 pt badge, name, count at the trailing edge.
                    ForEach(model.rows) { row in
                        let isSelected = row.id == model.selected
                        Button { if model.commitName() { model.select(row.id) } } label: {
                            HStack(spacing: 10) {
                                MTagBadge(color: TagPalette.color(for: row.tag).swiftUIColor, content: .letter(row.tag.name), size: 20)
                                Text(row.tag.name)
                                    .mText(isSelected ? .calloutMedium : .callout)
                                    .foregroundStyle(DS.token.textPrimary).lineLimit(1)
                                Spacer(minLength: 0)
                                Text("\(row.count)").mText(.caption)
                                    .foregroundStyle(isSelected ? DS.token.textSecondary : DS.token.textTertiary)
                                    .monospacedDigit()
                            }
                            .padding(.leading, 8).padding(.trailing, 10)
                            .frame(maxWidth: .infinity, minHeight: metrics.isMac ? 30 : 36, alignment: .leading)
                            .background(isSelected ? DS.token.controlActive : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(MPressStyle())
                        .accessibilityLabel("\(row.tag.name), \(TagEditorLogic.documentCountText(row.count))")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("tagRow_\(row.tag.name)")
                    }
                }
            }
            .scrollIndicators(.never)
            Button { if model.commitName() { model.select(nil) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).frame(width: 16, height: 16)
                    Text("New tag").mText(.calloutMedium)
                }
                .foregroundStyle(DS.token.accentBlue)
                .padding(.leading, 8).padding(.trailing, 10).padding(.top, 10).padding(.bottom, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(MPressStyle())
            .accessibilityLabel("New tag")
            .accessibilityIdentifier("tagNewButton")
        }
        .padding(.horizontal, 12)
    }
}

/// Figma: 137:65609 "Colours" — the nine tag colours: 30 pt rounded squares, 8 pt apart, the chosen one with a
/// 2 pt `text/primary` border. Each sits in a 44 pt target on iPad (the targets overlap a little: the pitch stays
/// Figma's 38 pt; Mac uses 30 pt targets).
struct MTagColorSwatches: View {
    @Binding var selection: ColorRGBA
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(TagPalette.colors.enumerated()), id: \.offset) { index, color in
                let chosen = selection == color
                Button { selection = color } label: {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(color.swiftUIColor)
                        .overlay {
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(chosen ? DS.token.textPrimary : DS.token.borderSubtle, lineWidth: chosen ? 2 : 1)
                        }
                        .frame(width: 30, height: 30)
                        .frame(width: metrics.isMac ? 38 : 44, height: metrics.isMac ? 30 : 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MPressStyle())
                .accessibilityLabel(TagPalette.names[index])
                .accessibilityValue(chosen ? "Selected" : "")
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("tagColor_\(TagPalette.names[index].lowercased())")
                .zIndex(chosen ? 1 : 0)
            }
        }
    }
}

/// Figma: 137:65600 "Edit" — the right column of the T1 sheet: the tag's preview and Done, the Name field, the
/// colours, and Delete tag (a two-step confirmation naming the tag and the documents it is on).
struct MTagEditorDetail: View {
    @Bindable var model: TagEditorModel
    let close: () -> Void
    /// Type at once. Not in a narrow window, where the keyboard would cover the list of tags.
    var autofocus = true
    @State private var confirmDelete = false
    @FocusState private var nameFocused: Bool
    @Environment(\.mMetrics) private var metrics

    private var trimmed: String { TagEditorLogic.trim(model.name) }
    private var shownName: String { trimmed.isEmpty ? (model.editing?.name ?? "New tag") : trimmed }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            MSectionLabel(title: "Name")
            nameField
            MSectionLabel(title: "Color")
            ScrollView(.horizontal) { MTagColorSwatches(selection: Binding(get: { model.color }, set: model.setColor)) }
            deleteRow
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24).padding(.top, 18)
        #if os(macOS)
        // The sheet's own Esc needs the focus inside it. While the question is up, Esc answers that.
        .background { if !confirmDelete { Button("Close") { close() }.keyboardShortcut(.cancelAction).hidden() } }
        #endif
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                MTagBadge(color: model.color.swiftUIColor, content: .letter(shownName), size: 32)
                Text(shownName).mText(.headline).foregroundStyle(DS.token.textPrimary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Done") { if model.commitName() { close() } }.buttonStyle(.mPlain)
                .accessibilityIdentifier("tagEditorDone")
        }
        .frame(minHeight: metrics.isMac ? 28 : 40)
    }

    private var nameField: some View {
        let shape = RoundedRectangle(cornerRadius: metrics.isMac ? 7 : 10)
        return TextField("Tag name", text: $model.name, prompt: Text("Tag name").foregroundStyle(DS.token.textTertiary))
            .textFieldStyle(.plain)
            .mText(.body).foregroundStyle(DS.token.textPrimary)
            .autocorrectionDisabled()
            .focused($nameFocused)
            .submitLabel(.done)
            .onSubmit { model.commitName() }
            .onChange(of: nameFocused) { _, focused in if !focused { model.commitName() } }
            .padding(.horizontal, 12)
            .frame(minHeight: metrics.isMac ? 28 : 40)
            .background(DS.token.surfaceRaised, in: shape)
            .overlay(shape.strokeBorder(nameFocused ? DS.token.accentBlue : DS.token.borderSubtle, lineWidth: nameFocused ? StrokeMetrics.standard.focusRingWidth : 1))
            .accessibilityLabel("Tag name")
            .accessibilityIdentifier("tagNameField")
            // Only when the editor opens, not on every tag change: tapping a row should not raise the keyboard over the sheet.
            .onAppear { if autofocus { DispatchQueue.main.async { nameFocused = true } } }
    }

    @ViewBuilder private var deleteRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if confirmDelete {
                Text(TagEditorLogic.deleteQuestion(tag: model.editing?.name, count: model.deleteCount))
                    .mText(.calloutMedium).foregroundStyle(DS.token.textPrimary)
                    .accessibilityIdentifier("tagDeleteQuestion")
                if let message = model.deleteMessage {
                    Text(message).mText(.caption).foregroundStyle(DS.token.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("tagDeleteMessage")
                }
                HStack(spacing: 8) {
                    Button("Delete Tag", role: .destructive, action: model.delete).buttonStyle(.mSecondary)
                        .accessibilityIdentifier("tagDeleteConfirm")
                    Button("Cancel") { confirmDelete = false }.buttonStyle(.mSecondary)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("tagDeleteCancel")
                }
            } else if model.editing != nil || !trimmed.isEmpty {
                Button { confirmDelete = true } label: {
                    Text("Delete Tag")
                        .mText(.calloutMedium).foregroundStyle(DS.token.accentRed)
                        .padding(.vertical, 6).padding(.trailing, 8)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MPressStyle())
                .accessibilityIdentifier("tagDeleteButton")
            }
        }
        .padding(.top, 10)
    }
}

/// The T1 sheet's owner: the tag being edited, the fields in the edit column, and every change applied to the library as
/// it is made.
@MainActor @Observable final class TagEditorModel {
    let session: AppSession
    /// The tag being edited (nil = New tag).
    private(set) var selected: UUID?
    var editing: Tag? { selected.flatMap { id in tags.first { $0.id == id } } }
    var name = ""
    var color: ColorRGBA = TagPalette.defaultColor
    var deleteMessage: String? {
        editing.map { TagEditorLogic.deleteMessage(tag: $0.name, documentCount: deleteCount) }
    }
    /// Bumped when the edit column should reload its fields for another tag.
    var generation = 0

    init(session: AppSession) { self.session = session }

    var tags: [Tag] { session.library.tags }

    var rows: [TagEditorRow] { TagEditorLogic.rows(tags: tags, counts: session.library.documentCounts(of: tags.map(\.id))) }

    /// Loads the edit column for `selected` (nil = New tag with the default colour).
    func loadFields() {
        name = editing?.name ?? ""
        color = editing.map(TagPalette.color(for:)) ?? TagPalette.defaultColor
        generation += 1
    }

    func select(_ id: UUID?) {
        selected = id
        loadFields()
    }

    /// Documents with the tag being edited (the delete confirmation's count).
    var deleteCount: Int { editing.flatMap { session.library.documentCounts(of: [$0.id])[$0.id] } ?? 0 }

    /// The name field was committed: rename, merge into the tag that already has the name, or create a new tag.
    @discardableResult
    func commitName() -> Bool {
        do {
            switch TagEditorLogic.outcome(for: name, editing: selected, in: tags) {
            case .invalid, .unchanged:
                name = editing?.name ?? ""
            case .rename(let newName):
                guard let id = selected else { return false }
                name = try session.library.renameOrMergeTag(id, to: newName).name
            case .merge(let other):
                if let id = selected { try session.library.renameOrMergeTag(id, to: other.name) }
                select(other.id)
            case .create(let newName):
                let creation = try session.library.createOrFindTag(name: newName, color: color)
                select(creation.tag.id)
            }
            return true
        } catch {
            session.errorMessage = error.localizedDescription
            return false
        }
    }

    /// A colour swatch was picked: recolour the edited tag (for a new tag the colour applies when it is created).
    func setColor(_ new: ColorRGBA) {
        color = new
        guard let tag = editing, tag.color != new else { return }
        session.perform { try session.library.setTagColor(tag.id, new) }
    }

    /// Confirmed: delete the tag from the library (off every document and page). A new tag whose name was typed
    /// but never committed can be deleted too: it is nothing yet, so the editor just closes that tab.
    func delete() {
        guard let tag = editing else {
            name = ""
            select(nil)
            return
        }
        session.perform { try session.library.deleteTag(tag.id) }
        if session.location == .tag(tag.id) { session.location = .home }
        select(TagEditorLogic.selection(after: nil, in: tags))
    }
}

/// Figma: 137:65577 "Tags sheet". The two-column editor: `MTagEditorList` (250 pt, `surface/window`) and
/// `MTagEditorDetail` (`surface/raised`).
struct TagEditorSheet: View {
    @State var model: TagEditorModel
    /// The list above the tag instead of beside it.
    let narrow: Bool
    let close: () -> Void

    var body: some View {
        let layout = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            MTagEditorList(model: model)
                .frame(width: narrow ? nil : 250)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(DS.token.surfaceWindow)
                .overlay(alignment: narrow ? .bottom : .trailing) {
                    DS.token.borderSeparator.frame(width: narrow ? nil : 1, height: narrow ? 1 : nil)
                }
            ScrollView {
                MTagEditorDetail(model: model, close: close, autofocus: !narrow || model.selected == nil && model.rows.isEmpty)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.bottom, 16)
            }
            .id(model.generation)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.token.surfaceRaised)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tagEditorSheet")
        .onAppear { model.loadFields() }
        .onChange(of: model.editing?.id) { _, _ in model.loadFields() }
        .onKeyPress(.escape) { close(); return .handled }
    }
}

// MARK: - Presentation from the library

/// One value per opening, so opening it again starts afresh.
struct TagEditorRequest: Identifiable, Equatable { let id = UUID() }

extension AppSession {
    /// Opens the V3.5 tag editor: every tag of the library with its document count, New tag, rename, recolour, delete.
    func openTagEditor() { tagEditor = TagEditorRequest() }
}

extension View {
    /// Draws the tag editor over this view when `session.tagEditor` is set.
    func tagEditorHost(_ session: AppSession) -> some View {
        overlay { TagEditorHost(session: session).animation(DS.motion.standard, value: session.tagEditor?.id) }
    }
}

/// The T1 tag editor over the whole workspace window (iPad: a centred sheet's size, 720 × 520, over the dim layer
/// and the status bar; Mac: in the window). See `AppSession.tagEditor`.
struct TagEditorHost: View {
    let session: AppSession

    var body: some View {
        if let request = session.tagEditor {
            DS.token.overlayDim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { session.tagEditor = nil }
                .accessibilityHidden(true)
                .transition(DS.motion.fade)
            GeometryReader { proxy in
                let top = min(157, max(16, proxy.size.height - 536))
                TagEditorSheet(model: TagEditorModel(session: session), narrow: proxy.size.width < WidthClass.workspaceMinimum,
                               close: { session.tagEditor = nil })
                    .frame(width: max(0, min(720, proxy.size.width - 32)),
                           height: max(0, min(520, proxy.size.height - top - 16)))
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .mElevation(.sheet)
                    .padding(.top, top)
                    .frame(maxWidth: .infinity)
            }
            .id(request.id)
            .transition(DS.motion.pop())
        }
    }
}
