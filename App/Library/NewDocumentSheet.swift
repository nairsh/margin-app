import MarginCore
import SwiftUI

// Figma: 136:33869 (✓ 3.5·N6 · iPad — New document), sheet 136:33967, header 136:33968.
/// The V3.5 "New document" sheet (N6): Name and Location, the paper templates, Color, Size and Orientation, then Cancel /
/// Create. Everything it decides is in `NewDocumentOptions` (MarginCore); this view binds to it. The sheet opens from "New Notebook with Options…" in the
/// menu of every "+" (`NewMenu`); the one-tap New Notebook stays the fast path.
struct NewDocumentSheet: View {
    let session: AppSession
    /// Where a new notebook goes when the sheet opens: the folder shown in the library (Home = top level).
    let folderID: UUID?
    var close: () -> Void

    @State private var options = NewDocumentOptions.defaults
    @State private var location: UUID?
    /// A paper of the user's own, chosen instead of one of the six; it brings its own size.
    @State private var own: PaperTemplate?
    @State private var creating: Task<Void, Never>?
    @FocusState private var titleFocused: Bool
    @Environment(\.mPhoneLayout) private var phoneLayout
    @State private var paperWidth: CGFloat = 0

    /// The remembered settings live with the app's other preferences (`Prefs`), so a UI test
    /// reset clears them like it clears the rest.
    private var preferences: UserDefaults { Prefs.store }
    private var folders: [Folder] { session.library.folders }
    private var metrics: MPlatformMetrics { MPlatformMetrics.current }

    var body: some View {
        MSheet {
            MSheetHeader(title: "New Notebook", cancel: close, confirmTitle: "Create", confirmDisabled: !options.canCreate || creating != nil,
                         confirm: create, cancelIdentifier: "newDocumentCancel", confirmIdentifier: "newDocumentCreate")
        } content: {
            // The Mac draws it as an overlay that hugs its content.
            if metrics.isMac { fields } else { ScrollView { VStack(alignment: .leading, spacing: 12) { fields } }.scrollBounceBehavior(.basedOnSize)
                .safeAreaPadding(.bottom, DS.space.lg) }   // the name and location stay clear of a landscape keyboard
        }
        .frame(maxWidth: metrics.isMac ? 552 : .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("newDocumentSheet")
        .onDisappear { creating?.cancel() }   // Cancel also stops a document being made
        .onAppear {
            options = NewDocumentMemory(defaults: preferences).load()
            location = folders.first { $0.id == folderID }?.id
        }
    }

    private var defaultTitle: String { NewDocumentCreator.defaultTitle(folderID: location, in: session.library) }

    @ViewBuilder private var fields: some View {
        // First, so the keyboard never covers what is typed (UX-112).
        let row = phoneLayout ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        row {
            VStack(alignment: .leading, spacing: 6) {
                MSectionLabel(title: "Name")
                HStack(spacing: 0) {
                    TextField("", text: $options.title, prompt: Text(defaultTitle).foregroundStyle(DS.token.textTertiary))
                        .textFieldStyle(.plain)
                        .mText(.body).foregroundStyle(DS.token.textPrimary)
                        .focused($titleFocused)
                        .submitLabel(.done)
                        .onSubmit(create)
                        .accessibilityLabel("Name")
                        .accessibilityIdentifier("notebookTitleField")
                    if !options.title.isEmpty {
                        Button { options.title = ""; titleFocused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(DS.token.textTertiary)
                                .frame(width: metrics.isMac ? 28 : 44, height: metrics.isMac ? 28 : 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Clear name").accessibilityIdentifier("clearNotebookTitle")
                    }
                }
                    .padding(.leading, 12).padding(.trailing, options.title.isEmpty ? 12 : 0)
                    .frame(minHeight: metrics.isMac ? 28 : 44)
                    .background(DS.token.surfaceRaised, in: fieldShape)
                    .overlay(fieldShape.strokeBorder(DS.token.borderSubtle))
                    .contentShape(fieldShape).onTapGesture { titleFocused = true }   // the field itself is one line of text high
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                MSectionLabel(title: "Location")
                locationField
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let message = options.titleProblem {
            Text(message).mText(.caption).foregroundStyle(DS.token.accentRed)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("newDocumentTitleError")
        }
        MSectionLabel(title: "Paper")
        paperRow
        OwnTemplatesRow(templates: session.shared.templates, selected: $own)
        VStack(alignment: .leading, spacing: 12) {
            optionRow("Color") {
                MSegmented(items: colourItems, selection: colourSelection)
                    .accessibilityLabel("Paper color")
            }
            optionRow("Size") {
                MSegmented(items: sizeItems, selection: sizeSelection)
                    .accessibilityLabel("Size")
            }
            optionRow("Orientation") {
                MSegmented(items: orientationItems, selection: orientationSelection)
                    .accessibilityLabel("Orientation")
                    .disabled(options.paperSize.isWide)
                    .opacity(options.paperSize.isWide ? 0.45 : 1)
            }
        }
        .disabled(own != nil).opacity(own == nil ? 1 : DS.metric.disabledOpacity)
    }

    // MARK: Paper (the shared TemplateGrid previews, in N6's six-template row)

    private var paperColumns: [GridItem] {
        // On a phone in portrait two rows of three.
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: phoneLayout && paperWidth < 552 ? 3 : 6)
    }

    private var paperRow: some View {
        LazyVGrid(columns: paperColumns, alignment: .leading, spacing: 12) {
            ForEach(NewDocumentOptions.templatePatterns, id: \.self) { pattern in
                paperTile(pattern)
            }
        }
        .padding(.bottom, 2)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paperWidth = $0 }
    }

    private func paperTile(_ pattern: PaperStyle.Pattern) -> some View {
        let selected = options.paper.pattern == pattern && own == nil
        let name = NewDocumentOptions.name(of: pattern)
        let shape = RoundedRectangle(cornerRadius: 6)
        return Button {
            options.select(pattern)
            own = nil
        } label: {
            VStack(spacing: 6) {
                PaperPreview(paper: PaperStyle(pattern: pattern, spacing: paperSpacing(pattern), lineColor: options.paper.lineColor,
                                               backgroundColor: options.paper.backgroundColor), size: options.pageSize)
                    .frame(width: metrics.isMac ? 70 : 78, height: metrics.isMac ? 88 : 98)
                    .dsShadow(DS.shadow.paper)
                    .overlay(shape.strokeBorder(DS.token.borderSubtle, lineWidth: 1))
                    .overlay(shape.strokeBorder(selected ? DS.token.accentBlue : .clear, lineWidth: selected ? 2 : 0))
                    .padding(2)
                Text(name).mText(selected ? .calloutMedium : .callout)
                    .foregroundStyle(selected ? DS.token.accentBlue : DS.token.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .mHitOutset()
        .accessibilityLabel("\(name) paper")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("template_\(pattern.rawValue)")
    }

    private func paperSpacing(_ pattern: PaperStyle.Pattern) -> Double {
        PaperStyle.catalog.first { $0.pattern == pattern }?.spacing ?? options.paper.spacing
    }

    // MARK: Options

    private func optionRow<Control: View>(_ title: String, @ViewBuilder control: @escaping () -> Control) -> some View {
        let label = Text(title).mText(.body).foregroundStyle(DS.token.textPrimary).accessibilityHidden(true)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { label; Spacer(minLength: 8); control() }
            VStack(alignment: .leading, spacing: 6) { label; control() }   // a narrow window
        }
        .frame(minHeight: metrics.isMac ? 30 : 34)
    }

    private var colourItems: [MSegmented<PaperColour?>.Item] {
        PaperColour.allCases.map { .init(id: $0, title: $0.title, identifier: "newDocumentColor_\($0.rawValue)") }
    }

    private var colourSelection: Binding<PaperColour?> {
        Binding(get: { options.paper.colour }, set: { if let colour = $0 { options.paper.select(colour) } })
    }

    private var sizeItems: [MSegmented<NewDocumentPaperSize>.Item] {
        NewDocumentPaperSize.allCases.map { size in
            .init(id: size, title: size.title, identifier: "newDocumentSize_\(size.rawValue)")
        }
    }

    private var sizeSelection: Binding<NewDocumentPaperSize> {
        Binding(get: { options.paperSize }, set: { options.select(size: $0) })
    }

    private var orientationItems: [MSegmented<NewDocumentOrientation>.Item] {
        NewDocumentOrientation.allCases.map { orientation in
            .init(id: orientation, title: orientation.title, identifier: "newDocumentOrientation_\(orientation.rawValue)")
        }
    }

    /// Slide 16:9 has no orientation to choose: Landscape shows as chosen in a dimmed control.
    private var orientationSelection: Binding<NewDocumentOrientation> {
        Binding(get: { options.orientationChoice ?? .landscape }, set: { value in
            guard options.orientationChoice != nil else { return }
            options.orientation = value
        })
    }

    // MARK: Location

    private var fieldShape: RoundedRectangle { RoundedRectangle(cornerRadius: metrics.isMac ? 7 : 10) }

    /// A folder in its own color, or the house for the library's top.
    @ViewBuilder private func locationIcon(_ id: UUID?) -> some View {
        if let folder = folders.first(where: { $0.id == id }) { MFolderGlyph(folder: folder, size: 15).frame(width: 18, height: 18) }
        else { Image(systemName: "house").font(.system(size: 14)).foregroundStyle(DS.token.textSecondary).frame(width: 18, height: 18) }
    }

    private var locationField: some View {
        let rows = NewDocumentLocations.rows(folders: folders)
        let current = NewDocumentLocations.name(for: location, folders: folders)
        let exists = location.map { id in folders.contains { $0.id == id } } ?? true
        return MMenu {
            ForEach(rows) { row in
                MMenuChoice(title: row.name, preview: AnyView(locationIcon(row.id).padding(.leading, CGFloat(row.depth) * 16)), chosen: row.id == (exists ? location : nil)) { location = row.id }
                .accessibilityIdentifier("newDocumentLocation_\(row.name)")
            }
        } label: {
            HStack(spacing: 8) {
                locationIcon(exists ? location : nil).accessibilityHidden(true)
                Text(current).mText(.body).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.token.textSecondary).frame(width: 16, height: 16).accessibilityHidden(true)
            }
            .padding(.leading, 12).padding(.trailing, 10)
            .frame(minHeight: metrics.isMac ? 28 : 44)
            .background(DS.token.surfaceRaised, in: fieldShape)
            .overlay(fieldShape.strokeBorder(DS.token.borderSubtle))
            .contentShape(fieldShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Location")
        .accessibilityValue(current)
        .accessibilityIdentifier("newDocumentLocation")
    }

    // MARK: Create

    /// Creates the notebook and closes the sheet. An over-long title makes nothing; the reason is already shown under
    /// the options (`options.titleProblem`).
    private func create() {
        guard options.canCreate, creating == nil else { return }
        if let own {
            creating = Task {
                defer { creating = nil }
                do {
                    let url = session.shared.templates.url(for: own.id)
                    session.createdNotebookID = try await session.library.importPDF(at: url, title: options.typedTitle ?? defaultTitle, folderID: location).id
                    close()
                } catch is CancellationError {} catch { session.errorMessage = error.localizedDescription }
            }
            return
        }
        var made = false
        session.perform {
            let summary = try NewDocumentCreator.create(options, folderID: location, in: session.library,
                                                        memory: NewDocumentMemory(defaults: preferences))
            session.createdNotebookID = summary.id
            made = true
        }
        if made { close() }
    }
}

#if os(iOS)
extension View {
    /// How N6 sits in its system sheet.
    func newDocumentPresentation() -> some View {
        frame(idealWidth: 600)
            .presentationBackground(DS.token.surfaceRaised)
            .presentationSizing(.form.fitted(horizontal: true, vertical: true))
    }
}
#endif
