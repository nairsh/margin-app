import MarginCore
import SwiftUI

// Figma: 136:41921 (N13 Export sheet, iPad), 140:20164 (M10 Mac export sheet), 139:95746 (B8 export in progress)
/// The V3.5 export sheet: Cancel / Export “Title” / Export, format cards (PDF, Image, Margin file),
/// pages (All n / Current / Range / Selected), options for the format, and the file name. While exporting it shows
/// B8's progress card with Cancel Export; afterwards the result with Share / Save. Export shares (iOS) or opens the
/// save panel (Mac) as soon as the file is ready.
struct ExportSheet: View {
    @Bindable var runner: ExportRunner
    let currentPageID: UUID?
    /// From Manage pages (T5): those pages, preselected.
    let selectedPageIDs: [UUID]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mMetrics) private var metrics
    @State private var kind: ExportKind = .pdf
    @State private var scope: Scope = .all
    @State private var rangeText = ""
    @State private var includeTemplate = true
    @State private var fileName = ""
    /// The name was typed by the person: switching format then only fixes the extension.
    @State private var nameEdited = false
    @FocusState private var rangeFocused: Bool
    @State private var optionsHeight: CGFloat = 0

    enum Scope: String, Hashable { case all, current, custom, selected }

    /// Read once when the sheet opens (the sheet is modal over the document).
    @State private var title = "Notebook"
    @State private var pages: [UUID] = []
    /// The pages with lines, dots or a grid. An imported PDF has none, and the option would seem to be about the PDF.
    @State private var ruled: Set<UUID> = []

    private var pageScope: ExportPageScope {
        // A Margin file always holds every page (its recordings, cards and PDFs span the notebook).
        guard kind.allowsPageSubset else { return .all }
        return switch scope {
        case .all: .all
        case .current: .current
        case .custom: .range(rangeText)
        case .selected: .selected
        }
    }

    /// The pages to export, or the reason the choice can't be used yet.
    private var resolved: Result<[UUID]?, ExportOptionError> {
        Result { () throws(ExportOptionError) in
            try ExportPageRange.pageIDs(for: pageScope, pages: pages, current: currentPageID, selected: selectedPageIDs)
        }
    }

    private var pageCount: Int {
        switch resolved {
        case .success(let ids): ids?.count ?? pages.count
        case .failure: pages.count
        }
    }

    var body: some View {
        MSheet {
            header
        } content: {
            if runner.running {
                steady(progressCard)
            } else if let output = runner.output {
                steady(result(output))
            } else {
                // Asks for its content's height (Figma hugs its content) and scrolls when that doesn't fit (large text).
                // One view tree, so the range field keeps focus when an error line appears.
                ScrollView {
                    options.padding(.bottom, 4)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { optionsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(idealHeight: optionsHeight > 0 ? optionsHeight : nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("exportSheet")
        .frame(maxWidth: .infinity, alignment: .top)
        .background(DS.token.surfaceRaised)
        .presentationBackground(DS.token.surfaceRaised)
        #if os(macOS)
        .frame(width: 560)
        .frame(minHeight: 430)
        #else
        .frame(idealWidth: 560)
        .presentationSizing(.form.fitted(horizontal: true, vertical: true))
        #endif
        .onAppear {
            if let notebook = try? runner.session.library.currentNotebook(runner.notebookID) {
                title = notebook.title.isEmpty ? "Untitled" : notebook.title
                pages = notebook.pages.map(\.id)
                ruled = Set(notebook.pages.filter(\.showsPaperTemplate).map(\.id))
            }
            if let selectedPageIDs, !selectedPageIDs.isEmpty, kind.allowsPageSubset { scope = .selected }
            fileName = ExportFileName.suggested(title: title, kind: kind, pageCount: pageCount)
        }
        .onChange(of: kind) { if !kind.allowsPageSubset { scope = .all }; renameForFormat() }
        .onChange(of: scope) { renameForFormat(); if scope == .custom { rangeFocused = true } }
        .onChange(of: rangeText) { renameForFormat() }
    }

    /// As tall as the options were, so the sheet keeps its size from the first choice to the finished file.
    private func steady(_ content: some View) -> some View {
        content.frame(minHeight: min(optionsHeight, 420), alignment: .center)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        if runner.running || runner.output != nil {
            MSheetHeader(title: runner.running ? "Exporting “\(title)”" : "Export “\(title)”",
                         confirmTitle: "Done", confirmDisabled: runner.busy, confirm: runner.running ? nil : { dismiss() },
                         confirmIdentifier: "exportDone")
        } else {
            MSheetHeader(title: "Export “\(title)”", cancel: { dismiss() }, confirmTitle: Self.confirmTitle,
                         confirmDisabled: !canExport, confirm: start,
                         cancelIdentifier: "exportDismiss", confirmIdentifier: "exportConfirm")
        }
    }

    /// "…" only where a question follows: the Mac asks where to save, the iPad starts at once.
    private static var confirmTitle: String { MPlatformMetrics.current.isMac ? "Export…" : "Export" }

    private var offersPaper: Bool {
        guard case .success(let ids) = resolved else { return !ruled.isEmpty }
        return !ruled.isDisjoint(with: ids ?? pages)
    }

    private var canExport: Bool {
        guard !runner.busy else { return false }
        if case .failure = resolved { return false }
        return true
    }

    private func start() {
        guard canExport, case .success(let ids) = resolved else { return }
        runner.start(.init(kind: kind, pageIDs: ids, includeTemplate: includeTemplate, fileName: fileName))
    }

    /// Keeps the file name's extension right for the format and page count; a name nobody typed follows the title.
    private func renameForFormat() {
        fileName = nameEdited ? ExportFileName.resolve(fileName, title: title, kind: kind, pageCount: pageCount)
            : ExportFileName.suggested(title: title, kind: kind, pageCount: pageCount)
    }

    // MARK: Options (N13)

    @ViewBuilder private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            MSectionLabel(title: "Format")
            HStack(spacing: 10) {
                formatCard(.pdf, title: "PDF", detail: "Pages as PDF", symbol: "doc.richtext")
                formatCard(.image, title: "Image", detail: pageCount == 1 ? "PNG image" : "PNG per page", symbol: "photo")
                formatCard(.bundle, title: "Margin file", detail: "Editable, for backup", symbol: "book.closed")
            }
            MSectionLabel(title: "Pages")
            MSegmented(items: scopeItems, selection: $scope)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Pages to export")
            if scope == .custom { rangeField }
            if !kind.allowsPageSubset {
                Text(TransferMessage.bundleAllPages).mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .accessibilityIdentifier("exportBundleAllPages")
            }
            if scope == .custom, case .success(let ids?) = resolved {
                Text("\(pageCountText(ids.count)) selected").mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .accessibilityIdentifier("exportRangeCount")
            }
            if let message = optionMessage {
                Text(message).mText(.caption).foregroundStyle(DS.token.accentRed)
                    .accessibilityIdentifier("exportRangeError")
            }
            if kind == .bundle || offersPaper { optionRows }
            if let message = runner.message { messageBlock(message) }
            VStack(alignment: .leading, spacing: 6) {
                MSectionLabel(title: "File name")
                TextField("File name", text: Binding(get: { fileName }, set: { fileName = $0; nameEdited = true }))
                    .onSubmit { renameForFormat() }
                    .modifier(FieldSurface())
                    .accessibilityLabel("File name")
                    .accessibilityHint("The file's extension follows the format")
                    .accessibilityIdentifier("exportFileName")
            }
        }
    }

    private var scopeItems: [MSegmented<Scope>.Item] {
        let subset = kind.allowsPageSubset
        var items: [MSegmented<Scope>.Item] = [
            .init(id: .all, title: "All \(pages.count)", identifier: "exportRange_all"),
            .init(id: .current, title: currentTitle, identifier: "exportRange_current", enabled: subset && currentPageID != nil),
            .init(id: .custom, title: "Range", identifier: "exportRange_custom", enabled: subset),
        ]
        // Only offered with a selection (from Manage pages); a dimmed segment would read "Coming soon".
        if let selectedPageIDs, !selectedPageIDs.isEmpty {
            items.append(.init(id: .selected, title: "Selected \(selectedPageIDs.count)", identifier: "exportRange_selected", enabled: subset))
        }
        return items
    }

    /// "Current (p. 2)": the sheet covers the page number.
    private var currentTitle: String {
        currentPageID.flatMap(pages.firstIndex(of:)).map { "Current (p. \($0 + 1))" } ?? "Current"
    }

    private var rangeField: some View {
        TextField("Pages, e.g. 1-3, 7", text: $rangeText)
            #if os(iOS)
            .keyboardType(.numbersAndPunctuation)
            #endif
            .focused($rangeFocused)
            .modifier(FieldSurface())
            .accessibilityLabel("Page range")
            .accessibilityHint("Page numbers and ranges, like 1-3, 7")
            .accessibilityIdentifier("exportRangeField")
    }

    /// Shown only once something was typed (an empty range just keeps Export disabled).
    private var optionMessage: String? {
        guard case .failure(let error) = resolved else { return nil }
        if error == .emptyRange && rangeText.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        return error.message
    }

    private func formatCard(_ format: ExportKind, title: String, detail: String, symbol: String) -> some View {
        let selected = kind == format
        let shape = RoundedRectangle(cornerRadius: metrics.isMac ? 8 : 12)
        return Button { kind = format } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 18)).frame(width: 22, height: 22)
                    .foregroundStyle(selected ? DS.token.accentBlue : DS.token.textPrimary)
                Text(title).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary)
                Text(detail).mText(.caption).foregroundStyle(DS.token.textSecondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.top, 12).padding(.bottom, 10).padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: metrics.isMac ? 44 : 92)
            .background(selected ? DS.token.surfaceRaised : DS.token.surfaceWindow, in: shape)
            .overlay(shape.strokeBorder(selected ? DS.token.accentBlue : DS.token.borderSubtle, lineWidth: selected ? 2 : 1))
            .contentShape(shape)
            .accessibilityElement(children: .ignore)
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("exportFormat_\(format.rawValue)")
    }

    private static let bundleDetail = "Ink, text, images, tags, links and the original PDFs. Page history isn't included."

    @ViewBuilder private var optionRows: some View {
        let shape = RoundedRectangle(cornerRadius: metrics.isMac ? 8 : 12)
        VStack(spacing: 0) {
            switch kind {
            case .pdf, .image:
                MSettingsRow(title: "Include the paper (lines, dots)") {
                    // The row draws the title; the switch keeps it as its VoiceOver label.
                    Toggle("Include the paper (lines, dots)", isOn: $includeTemplate)
                        .labelsHidden().toggleStyle(.marginSwitch)
                        .mHitOutset()
                        .accessibilityIdentifier("exportIncludeTemplate")
                }
            case .bundle:
                MSettingsRow(title: "Stays editable",
                             subtitle: Self.bundleDetail)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Stays editable: \(Self.bundleDetail)")
            }
        }
        .background(DS.token.surfaceWindow, in: shape)
        .overlay(shape.strokeBorder(DS.token.borderSubtle))
        .accessibilityElement(children: .contain)
    }

    private func messageBlock(_ message: String) -> some View {
        Text(message).mText(.callout).foregroundStyle(DS.token.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("exportMessage")
            .accessibilityLabel(Text("Export problem: \(message)"))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.token.surfaceWindow, in: RoundedRectangle(cornerRadius: metrics.isMac ? 8 : 12))
    }

    // MARK: In progress (B8)

    private var formatName: String {
        switch runner.lastRequest.kind {
        case .pdf: "PDF"
        case .image: "PNG images"
        case .bundle: "Margin file"
        }
    }

    private var progressCard: some View {
        let total = max(1, runner.total)
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(formatName) · \(pageCountText(total)) to “\(fileName)”")
                .mText(.callout).foregroundStyle(DS.token.textSecondary)
            LibraryProgressBar(fraction: Double(runner.done) / Double(total))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Export progress")
                .accessibilityValue("\(runner.done) of \(pageCountText(total))")
                .accessibilityIdentifier("exportProgress")
            HStack {
                Text("\(runner.done) of \(pageCountText(total))").accessibilityHidden(true)   // the bar above says it
                Spacer()
                if let left = runner.timeLeft { Text(left) }
            }
            .mText(.caption).foregroundStyle(DS.token.textSecondary).monospacedDigit()
            Text("Closing this sheet cancels the export.")
                .mText(.callout).foregroundStyle(DS.token.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel Export") { runner.cancel() }
                    .buttonStyle(.mSecondary)
                    .accessibilityIdentifier("exportCancel")
            }
        }
        .padding(.top, 4)
    }

    // MARK: Result

    private func result(_ output: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Your export is ready", systemImage: "checkmark.circle.fill")
                .mText(.bodyMedium).foregroundStyle(DS.token.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("exportReady")
            Text(output.lastPathComponent).mText(.callout).foregroundStyle(DS.token.textSecondary)
                .accessibilityIdentifier("exportFileResult")
            if let note = runner.unreadableNote {
                Label(note, systemImage: "exclamationmark.triangle").mText(.callout).foregroundStyle(DS.token.textPrimary)
                    .accessibilityIdentifier("exportUnreadablePages")
            }
            HStack(spacing: 10) {
                #if os(iOS)
                Button("Share or Save…", systemImage: "square.and.arrow.up") { runner.share(output) }
                    .buttonStyle(.mPrimary).disabled(runner.preparingShare).accessibilityIdentifier("shareExportButton")
                #else
                Button("Save…", systemImage: "square.and.arrow.down") { runner.share(output) }
                    .buttonStyle(.mPrimary).disabled(runner.preparingShare).accessibilityIdentifier("shareExportButton")
                #endif
                Button("Export again") { runner.output = nil; runner.message = nil }
                    .buttonStyle(.mSecondary).disabled(runner.preparingShare)
                #if DEBUG
                if TestHooks.current.reset, runner.lastRequest.kind == .bundle {
                    Button("Import exported bundle") { runner.importOutputForTests() }
                        .buttonStyle(.mPlain).accessibilityIdentifier("importExportedFixture")
                }
                #endif
            }
            if runner.preparingShare { ProgressView("Preparing to share…").mText(.callout) }
            if let message = runner.message {
                Text(message).mText(.callout).foregroundStyle(DS.token.textSecondary)
                    .accessibilityIdentifier("exportMessage")
            }
        }
    }
}

/// The bordered text field of the export options.
private struct FieldSurface: ViewModifier {
    @Environment(\.mMetrics) private var metrics

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: metrics.isMac ? 6 : 10)
        content
            .textFieldStyle(.plain)
            .mText(.body).foregroundStyle(DS.token.textPrimary)
            .autocorrectionDisabled()
            .padding(.horizontal, 12)
            .frame(minHeight: metrics.isMac ? 28 : 40)
            .background(DS.token.surfaceRaised, in: shape)
            .overlay(shape.strokeBorder(DS.token.borderSubtle))
    }
}
