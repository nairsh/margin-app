import MarginCore
import SwiftUI

/// Shared by new notebooks, page insertion and changes to selected pages.
struct TemplateGrid: View {
    @Environment(\.mStroke) private var stroke
    @Binding var paper: PaperStyle
    @Binding var size: PageSize
    var allowsSize = true
    /// A paper of the user's own is chosen instead (`OwnTemplatesRow`).
    var own: Binding<PaperTemplate?> = .constant(nil)
    /// False where the caller shows the colour row itself (the Mac new-notebook form).
    var showsColour = true
    var body: some View {
        VStack(alignment: .leading, spacing: DS.space.lg) {
            if showsColour {
                DSGroupedCard {
                    ViewThatFits(in: .horizontal) {
                        HStack { Text("Paper color"); Spacer(); PaperColourSwatches(paper: $paper) }
                        VStack(alignment: .leading) { Text("Paper color"); PaperColourSwatches(paper: $paper) }
                    }.mText(.callout).padding(.horizontal, DS.space.md).frame(minHeight: DS.metric.popoverRow)
                }
            }
            if allowsSize {
                Picker("Page size", selection: $size) { Text("A4").tag(PageSize.a4); Text("Letter").tag(PageSize.letter) }
                    .pickerStyle(.segmented).accessibilityIdentifier("paperSizePicker")
            } else {
                Text("Page sizes and existing content stay in place.").mText(.caption).foregroundStyle(DS.token.textSecondary)
            }
            Text("Paper Templates").mText(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 160))], spacing: DS.space.lg) {
                ForEach(PaperStyle.catalog, id: \.pattern) { style in
                    let selected = paper.pattern == style.pattern && own.wrappedValue == nil
                    Button { paper.pattern = style.pattern; paper.spacing = style.spacing; own.wrappedValue = nil } label: {
                        VStack(spacing: DS.space.sm) {
                            PaperPreview(paper: PaperStyle(pattern: style.pattern, spacing: style.spacing, lineColor: paper.lineColor, backgroundColor: paper.backgroundColor), size: size)
                                .frame(height: 140).dsShadow(DS.shadow.paper)
                                .overlay(Rectangle().strokeBorder(DS.token.borderSeparator, lineWidth: stroke.hairlineWidth))   // the page edge in dark mode
                                .overlay(Rectangle().stroke(selected ? DS.token.accentFill : .clear, lineWidth: stroke.selectionRingWidth))
                            Text(NewDocumentOptions.name(of: style.pattern)).mText(.caption).foregroundStyle(DS.token.textPrimary)
                        }.padding(DS.space.xs)
                    }.buttonStyle(.plain).accessibilityIdentifier("template_\(style.pattern.rawValue)")
                        .accessibilityLabel(NewDocumentOptions.name(of: style.pattern))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

/// "Change template" for the chosen pages.
struct ChangeTemplateView: View {
    let editor: EditorState
    let pageIDs: [UUID]
    var title = "Change template"
    var body: some View {
        let first = editor.document.notebook.pages.first { pageIDs.contains($0.id) }
        TemplatePicker(title: title, allowsSize: false, apply: { paper, _ in
            editor.commitAndChange { try editor.document.setPaper(paper, forPages: pageIDs) }
        }, paper: first?.paper ?? .blank, size: first?.size ?? .a4)
    }
}

/// "Page Template…" in the library: all pages of a document that isn't open. Pages of a PDF have no paper to see.
struct DocumentTemplateSheet: View {
    let session: AppSession
    let notebookID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var editor: EditorState?
    var body: some View {
        Group {
            if let editor {
                let pages = editor.document.notebook.pages, plain = pages.filter { $0.pdfBacking == nil }
                ChangeTemplateView(editor: editor, pageIDs: (plain.isEmpty ? pages : plain).map(\.id), title: "Template for all pages")
            } else { ProgressView().padding(40) }
        }
        .onAppear {
            guard editor == nil else { return }
            do { editor = try session.shared.editor(for: notebookID) } catch { session.errorMessage = error.localizedDescription; dismiss() }
        }
    }
}

/// White / cream / dark page colour; also picks line colours that stay readable on it.
struct PaperColourSwatches: View {
    @Environment(\.mStroke) private var stroke
    @Binding var paper: PaperStyle
    private let colors: [ColorRGBA] = [.white, .init(r: 255, g: 249, b: 225), .init(r: 35, g: 39, b: 47)]
    var body: some View {
        HStack(spacing: DS.space.xs) {
            ForEach(Array(colors.enumerated()), id: \.offset) { index, color in
                DSColourSwatch(color: color.swiftUIColor, label: ["White paper", "Cream paper", "Dark paper"][index], selected: paper.backgroundColor == color) {
                    paper.backgroundColor = color
                    paper.lineColor = index == 2 ? .init(r: 100, g: 110, b: 125) : .ruleBlue
                }.overlay(Circle().strokeBorder(DS.token.borderSeparator, lineWidth: stroke.hairlineWidth).padding(DS.metric.swatchInset)).accessibilityIdentifier("paperColor\(index)")
            }
        }
    }
}

struct PaperPreview: View {
    let paper: PaperStyle
    var size: PageSize = .a4
    @State private var image: CGImage?
    private var key: String { "\(paper)-\(size)" }
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else { Rectangle().fill(paper.backgroundColor.swiftUIColor).aspectRatio(size.width / size.height, contentMode: .fit) }
        }.task(id: key) {
            // The page's top left corner, enlarged, with the lines twice as far from the paper's color: at a true scale
            // and color a thumbnail's lines and dots can't be seen.
            var paper = paper
            let (line, back) = (paper.lineColor, paper.backgroundColor)
            func strong(_ part: KeyPath<ColorRGBA, UInt8>) -> UInt8 {
                UInt8(clamping: 2 * Int(line[keyPath: part]) - Int(back[keyPath: part]))
            }
            paper.lineColor = ColorRGBA(r: strong(\.r), g: strong(\.g), b: strong(\.b), a: line.a)
            let page = PageInfo(size: PageSize(width: size.width * 0.3, height: size.height * 0.3), paper: paper)
            image = PageRenderer.thumbnail(page: page, content: PageContent(pageID: page.id), maxPixelSize: 240)
        }
    }
}

#if os(macOS)
/// Mac template sheet content (ref 086): a preview with its name beside the Size and Color rows, then the template shelf.
/// Same bindings and identifiers as `TemplateGrid`, which the new-notebook sheet and iOS keep.
private struct TemplateSheetBody: View {
    @Environment(\.mStroke) private var stroke
    @Binding var paper: PaperStyle
    @Binding var size: PageSize
    var allowsSize: Bool
    var own: Binding<PaperTemplate?>
    private let colours: [(name: String, color: ColorRGBA, line: ColorRGBA)] = [
        ("White", .white, .ruleBlue), ("Cream", .init(r: 255, g: 249, b: 225), .ruleBlue), ("Dark", .init(r: 35, g: 39, b: 47), .init(r: 100, g: 110, b: 125)),
    ]
    private var colourName: String { colours.first { $0.color == paper.backgroundColor }?.name ?? "Custom" }
    private func name(_ pattern: PaperStyle.Pattern) -> String { NewDocumentOptions.name(of: pattern) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space.xl) {
            HStack(alignment: .top, spacing: DS.space.xl) {
                VStack(alignment: .leading, spacing: DS.space.sm) {
                    caps("Paper")
                    PaperPreview(paper: paper, size: size).frame(width: DS.metric.templatePreview.width, height: DS.metric.templatePreview.height)
                        .dsShadow(DS.shadow.paper).overlay(Rectangle().strokeBorder(DS.token.borderSeparator, lineWidth: stroke.hairlineWidth))
                    Text(name(paper.pattern)).mText(.caption).foregroundStyle(DS.token.textSecondary)
                }
                VStack(alignment: .leading, spacing: DS.space.sm) {
                    caps("Paper Templates")
                    DSGroupedCard {
                        if allowsSize {
                            row("Size", value: size == .letter ? "Letter" : "A4") {
                                Button("A4") { size = .a4 }
                                Button("Letter") { size = .letter }
                            }.accessibilityIdentifier("paperSizePicker")
                        } else {
                            HStack { Text("Size").foregroundStyle(DS.token.textSecondary); Spacer(); Text("Unchanged") }
                                .mText(.callout).padding(.horizontal, DS.space.md).frame(height: DS.metric.compactRow)
                        }
                        DSSeparator().padding(.horizontal, DS.space.md)
                        row("Color", value: colourName) {
                            ForEach(Array(colours.enumerated()), id: \.offset) { index, item in
                                Button(item.name) { paper.backgroundColor = item.color; paper.lineColor = item.line }.accessibilityIdentifier("paperColor\(index)")
                            }
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: DS.space.md) {
                Text("Paper Templates").mText(.headline)
                Text("Essentials").mText(.headlineSmall).foregroundStyle(DS.token.textSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: DS.metric.shelfCell.width), spacing: DS.space.lg)], alignment: .leading, spacing: DS.space.lg) {
                    ForEach(PaperStyle.catalog, id: \.pattern) { style in
                        let selected = paper.pattern == style.pattern && own.wrappedValue == nil
                        Button { paper.pattern = style.pattern; paper.spacing = style.spacing; own.wrappedValue = nil } label: {
                            VStack(spacing: DS.space.xs) {
                                PaperPreview(paper: PaperStyle(pattern: style.pattern, spacing: style.spacing, lineColor: paper.lineColor, backgroundColor: paper.backgroundColor), size: size)
                                    .frame(width: DS.metric.shelfCell.width, height: DS.metric.shelfCell.height)
                                    .dsShadow(DS.shadow.paper)
                                    .overlay(Rectangle().strokeBorder(DS.token.borderSeparator, lineWidth: stroke.hairlineWidth))
                                    .overlay(Rectangle().stroke(selected ? DS.token.accentFill : .clear, lineWidth: stroke.selectionRingWidth))
                                    .overlay(alignment: .bottomTrailing) {
                                        if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.token.accentFill, DS.token.surfaceWindow).padding(DS.space.xs) }
                                    }
                                Text(name(style.pattern)).mText(.caption).foregroundStyle(DS.token.textPrimary)
                            }
                        }.buttonStyle(.plain).accessibilityIdentifier("template_\(style.pattern.rawValue)")
                            .accessibilityLabel(name(style.pattern)).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func caps(_ text: String) -> some View {
        Text(text.uppercased()).mText(.sectionLabel).foregroundStyle(DS.token.textSecondary)
    }
    /// "Size  value ⌄" row that opens a menu (ref 086).
    private func row<Items: View>(_ title: String, value: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        MMenu(content: items) {
            HStack(spacing: DS.space.sm) {
                Text(title).foregroundStyle(DS.token.textSecondary)
                Spacer()
                Text(value)
                Image(systemName: "chevron.down").mText(.caption).foregroundStyle(DS.token.textSecondary)
            }.mText(.callout).foregroundStyle(DS.token.textPrimary).padding(.horizontal, DS.space.md).frame(height: DS.metric.compactRow).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
#endif

struct TemplatePicker: View {
    let title: String
    let allowsSize: Bool
    let apply: (PaperStyle, PageSize) -> Bool
    /// Set for a new page: the user's own papers can be chosen too. Not for changing a page, whose size and PDF stay.
    var templates: PaperTemplates?
    var applyOwn: (PaperTemplate) -> Void = { _ in }
    @State private var own: PaperTemplate?
    @Environment(\.dismiss) private var dismiss
    @State var paper: PaperStyle
    @State var size: PageSize
    #if os(macOS)
    /// 27 pt circular header button (ref 086 frames [348,131,27,27]).
    private func circularButton(_ symbol: String, label: String, confirm: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: DS.metric.smallGlyph, weight: .semibold))
                .foregroundStyle(confirm ? DS.token.textOnAccent : DS.token.textPrimary)
                .frame(width: DS.metric.smallToolbar.width, height: DS.metric.smallToolbar.width)
                .background(Circle().fill(confirm ? DS.token.accentFill : DS.token.controlActive)).contentShape(Circle())
        }.buttonStyle(.plain).dsTooltip(label).accessibilityLabel(label)
    }
    #endif
    private func confirm() {
        if let own { applyOwn(own); dismiss() } else if apply(paper, size) { dismiss() }
    }
    var body: some View {
        #if os(macOS)
        // Template sheet (ref 086): circular cancel / confirm around a centred title.
        VStack(spacing: 0) {
            HStack {
                circularButton("xmark", label: "Cancel") { dismiss() }
                Spacer()
                Text(title).mText(.headlineSmall)
                Spacer()
                circularButton("checkmark", label: "Apply", confirm: true) { confirm() }
                    .accessibilityIdentifier("applyTemplateButton")
            }.padding(.horizontal, DS.space.md).frame(height: DS.metric.header)
            DSSeparator()
            ScrollView {
                VStack(alignment: .leading, spacing: DS.space.xl) {
                    TemplateSheetBody(paper: $paper, size: $size, allowsSize: allowsSize, own: $own)
                    if let templates { OwnTemplatesRow(templates: templates, selected: $own) }
                }.padding(DS.space.xl)
            }
        }.foregroundStyle(DS.token.textPrimary).background(DS.token.surfaceWindow)
            .frame(width: DS.metric.sheet.width, height: DS.metric.sheet.height)
        #else
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    TemplateGrid(paper: $paper, size: $size, allowsSize: allowsSize, own: $own)
                    if let templates { OwnTemplatesRow(templates: templates, selected: $own) }
                }.padding(24)
            }
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply") { confirm() }.accessibilityIdentifier("applyTemplateButton")
                    }
                }
        }
        #endif
    }
}
