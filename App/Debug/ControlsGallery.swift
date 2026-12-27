#if DEBUG
import SwiftUI

/// The V3.5 base controls (Controls.swift), iPad metrics on the left and Mac metrics on the right, to compare
/// with the Figma components page (`116:8676`, base components `2:2`).
/// Launch with `-MarginUITestReset YES -MarginScreenshotState controls` (add `-MarginScreenshotAppearance dark`).
struct ControlsGallery: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("V3.5 base controls").mText(.titleLarge)
                    Text((scheme == .dark ? "Dark" : "Light") + (contrast == .increased ? " · Increased contrast" : ""))
                        .mText(.footnote).foregroundStyle(DS.token.textSecondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 40) { columns }
                    VStack(alignment: .leading, spacing: 40) { columns }
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(DS.token.textPrimary)
        .background(DS.token.surfaceWindow)
        .mMeasuresWidthClass()
        .accessibilityIdentifier("controlsGallery")
    }

    @ViewBuilder private var columns: some View {
        ControlsColumn(title: "iPad").environment(\.mMetrics, .iPad)
        ControlsColumn(title: "Mac").environment(\.mMetrics, .mac)
    }
}

private struct ControlsColumn: View {
    let title: String
    @State private var tool = 1
    @State private var view = "paged"
    @State private var tab = 0
    @State private var navigator = 0
    @State private var query = ""
    @State private var filled = "Eigen"

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(title).mText(.titleMedium)

            section("ToolButton 116:10950 · Regular / Compact · default, active, disabled") {
                ForEach([MToolButton.Size.regular, .compact], id: \.self) { size in
                    HStack(spacing: 0) {
                        ForEach(Array(["pencil.tip", "highlighter", "eraser", "lasso"].enumerated()), id: \.offset) { i, symbol in
                            MToolButton(symbol: symbol, label: symbol, isActive: tool == i, size: size) { tool = i }
                        }
                        MToolButton(symbol: "arrow.uturn.backward", label: "Undo", size: size) {}.disabled(true)
                    }
                }
            }

            section("Button 32:3919 · Primary, Secondary, Plain, icon, disabled") {
                HStack(spacing: 10) {
                    Button("Create") {}.buttonStyle(.mPrimary)
                    Button("Secondary") {}.buttonStyle(.mSecondary)
                    Button("Cancel") {}.buttonStyle(.mPlain)
                }
                HStack(spacing: 10) {
                    Button("New page", systemImage: "plus") {}.buttonStyle(.mPrimary)
                    Button("Create") {}.buttonStyle(.mPrimary).disabled(true)
                    Button("Secondary") {}.buttonStyle(.mSecondary).disabled(true)
                }
            }

            section("Segment 32:3898 · hugging, filling, icons, disabled") {
                MSegmented(items: [.init(id: "paged", title: "Paged"), .init(id: "scroll", title: "Scroll"),
                                   .init(id: "spread", title: "Spread")], selection: $view)
                MSegmented(["Presets", "Custom", "History"], selection: $tab, fillsWidth: true).frame(width: 300)
                MSegmented(items: [.init(id: 0, title: "Pages", symbol: "doc"), .init(id: 1, title: "Bookmarks", symbol: "bookmark"),
                                   .init(id: 2, title: "Outline", symbol: "list.bullet.indent")],
                           selection: $navigator, fillsWidth: true).frame(width: 240)
                MSegmented(["One", "Two"], selection: .constant(1)).disabled(true)
            }

            section("PopUpButton 146:166653 · SplitButton 146:166661") {
                HStack(spacing: 12) {
                    MPopUpButton(title: "All types") { Button("Notebooks") {}; Button("PDFs") {} }
                    MPopUpButton(title: "PDFs", isFiltered: true) { Button("All types") {} }
                    MSplitButton(title: "New Notebook", action: {}) {
                        Button("Note", systemImage: "doc.text") {}
                        Button("Board", systemImage: "square.on.square") {}
                        Button("Import PDF", systemImage: "square.and.arrow.down") {}
                    }
                }
            }

            section("TagBadge 31:26181 · SectionLabel 32:3935") {
                HStack(spacing: 12) {
                    MTagBadge(color: MTagBadge.Palette.red, content: .symbol("exclamationmark"))
                    MTagBadge(color: MTagBadge.Palette.blue, content: .symbol("graduationcap.fill"))
                    MTagBadge(color: MTagBadge.Palette.orange, content: .symbol("arrow.clockwise"))
                    MTagBadge(color: MTagBadge.Palette.yellow, content: .symbol("star.fill"))
                    MTagBadge(color: MTagBadge.Palette.blue, content: .letter("E"))
                    MSectionLabel(title: "Paper")
                }
            }

            section("SearchField 81:4771 · empty, filled") {
                MSearchField(text: $query, prompt: "Search").frame(width: 260)
                MSearchField(text: $filled, prompt: "Search").frame(width: 260)
            }

            section("Popover 119:1199 with MenuItem 32:3932") {
                MPopover {
                    MMenuItem(title: "Rename", symbol: "pencil") {}
                    MMenuItem(title: "Duplicate", symbol: "plus.square.on.square") {}
                    MMenuItem(title: "Move to folder", symbol: "folder") {}.disabled(true)
                }
                .mPanel(cornerRadius: 16, elevation: .popover)
            }

            section("Sheet 119:1221 with SheetHeader 83:102794 · title only, with subtitle") {
                MSheet {
                    MSheetHeader(title: "New document", cancel: {}, confirmTitle: "Create") {}
                } content: {
                    Text("Body slot: 12 pt rows.").mText(.callout).foregroundStyle(DS.token.textSecondary)
                }
                .frame(width: 560).mPanel(cornerRadius: 20, elevation: .sheet)
                MSheetHeader(title: "Move 3 items", subtitle: "Choose a folder", cancel: {}, confirmTitle: "Move") {}
                    .frame(width: 512)
            }

            section("Toast 119:1267") {
                MToast(message: "“Linear Algebra” finished downloading", actionTitle: "Open")
                MToast(message: "Exported 12 pages")
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).mText(.section).foregroundStyle(DS.token.textSecondary)
            content()
        }
    }
}
#endif
