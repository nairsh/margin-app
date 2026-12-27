import MarginCore
import SwiftUI

#if os(iOS)
/// The iPhone layout's tool row, also used by the narrowest iPad windows. The workspace has its own bars (`EditorTopBar.swift`).
struct EditorToolbar: View {
    @Bindable var editor: EditorState
    @State private var optionsTool: EditorTool?
    /// The newer tool the shared "More tools" button shows when none of them is selected: the last one used.
    @State private var lastExtraTool = EditorTool.pencil
    var insertImage: () -> Void
    /// The person's text size, for the options panels: the bar's own cap doesn't apply to them.
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        ViewThatFits(in: .horizontal) {
            toolbar(tight: false)
            // iPhone width: "Draw with finger" stays in the More menu, and the row scrolls rather than clipping
            // its last buttons in a 320 pt window.
            ScrollView(.horizontal, showsIndicators: false) { toolbar(tight: true) }
                .background(.bar)
        }
        .mTypeRole(.toolbar)   // the bar can't grow with the text size
        .onChange(of: editor.tool) { _, tool in if Self.extraTools.contains(tool) { lastExtraTool = tool } }
        .showsRequestedToolOptions(editor, in: $optionsTool)
    }
    /// Tools added with the Mac redesign (PR #20) share one "More tools" button after the original five, so record and
    /// recordings stay on screen.
    private static let extraTools: [EditorTool] = [.pencil, .shapes, .sticky, .laser]
    private static let coreTools: [EditorTool] = EditorTool.allCases.filter { !extraTools.contains($0) }
    private func toolbar(tight: Bool) -> some View {
            // Tight: 40 × 44 buttons, the iOS minimum tap height.
            let size = tight ? CGSize(width: 40, height: 44) : CGSize(width: 38, height: 38)
            return HStack(spacing: 5) {
                ForEach(Self.coreTools, id: \.self) { tool in
                    toolButton(tool, size: size)
                }
                extraToolsButton(size: size)
                if tight {
                    // The scrolling bar of a narrow window (375 pt in iPad windowing) shows eight buttons: record and
                    // recordings come before Insert image and Shapes so they stay on screen.
                    audioButtons(size: size)
                    insertImageButton(size: size)
                    shapeSnapButton(size: size)
                } else {
                    insertImageButton(size: size)
                    shapeSnapButton(size: size)
                    audioButtons(size: size)
                }
                Spacer(minLength: 0)
                if !tight {
                    Button { editor.drawWithFinger.toggle() } label: {
                        Image(systemName: editor.drawWithFinger ? "hand.draw" : "applepencil")
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("Draw with finger").accessibilityValue(editor.drawWithFinger ? "On" : "Off")
                        .accessibilityIdentifier("fingerDrawingButton")
                        .dsTooltip(editor.drawWithFinger ? "Finger draws; use two fingers to scroll" : "Pencil draws; use one finger to scroll")
                }
            }.padding(.horizontal, 10).padding(.vertical, 4).background(.bar)
    }

    /// A button's symbol, on a blue tile while it is on.
    private func glyph(_ symbol: String, size: CGSize, on: Bool = false) -> some View {
        Image(systemName: symbol).font(.title3).frame(width: size.width, height: size.height)
            .background(on ? Color.blue.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }

    private func insertImageButton(size: CGSize) -> some View {
        Button(action: insertImage) { glyph("photo", size: size) }
            .buttonStyle(.plain).accessibilityLabel("Insert Image").accessibilityIdentifier("insertImageButton").largeContentViewer()
    }

    private func shapeSnapButton(size: CGSize) -> some View {
        Button { editor.toggleShapeSnap() } label: { glyph("pencil.tip.crop.circle", size: size, on: editor.shapeTool) }
            .buttonStyle(.plain).foregroundStyle(editor.shapeTool ? .blue : .primary)
            .accessibilityLabel("Snap Drawn Shapes").accessibilityValue(editor.shapeTool ? "On" : "Off").accessibilityIdentifier("shapeToolButton")
            .largeContentViewer()
    }

    private func toolButton(_ tool: EditorTool, size: CGSize) -> some View {
        Button {
            if editor.tool == tool { optionsTool = tool }
            else { editor.selectTool(tool) }
        } label: {
            glyph(tool.symbol, size: size, on: editor.tool == tool)
        }.buttonStyle(.plain).foregroundStyle(editor.tool == tool ? .blue : .primary)
            .accessibilityLabel(tool.title).accessibilityIdentifier(tool.identifier)
            .accessibilityValue(editor.chromeToolValue(tool))
            .accessibilityHint(editor.tool == tool ? "Opens \(tool.title) options" : "")
            .accessibilityAddTraits(editor.tool == tool ? .isSelected : [])
            .largeContentViewer()
            .toolKeyboardShortcut(tool)
            .popover(isPresented: Binding(get: { optionsTool == tool }, set: { if !$0 { optionsTool = nil } })) { optionsPanel }
    }

    /// One button for pencil, shapes, sticky notes and laser when the bar is short of room. It acts like a tool button
    /// for the one it shows (tap selects it, a second tap opens its options); a long press picks another of them.
    private func extraToolsButton(size: CGSize) -> some View {
        let selected: EditorTool? = Self.extraTools.contains(editor.tool) ? editor.tool : nil
        let shown: EditorTool = selected ?? lastExtraTool
        var value = ""
        if let selected {
            let detail: String = editor.chromeToolValue(selected)
            value = detail.isEmpty ? selected.label : "\(selected.label), \(detail)"
        }
        return Menu {
            ForEach(Self.extraTools, id: \.self) { tool in
                Button(tool.label, systemImage: tool.symbol) { editor.selectTool(tool) }
            }
        } label: {
            glyph(shown.symbol, size: size, on: selected != nil)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).padding(2).accessibilityHidden(true)
                }
        } primaryAction: {
            if editor.tool == shown { optionsTool = shown } else { editor.selectTool(shown) }
        }
        .menuIndicator(.hidden).buttonStyle(.plain).foregroundStyle(selected != nil ? .blue : .primary)
        .accessibilityLabel("More tools").accessibilityValue(value).accessibilityIdentifier("toolMoreTools")
        .accessibilityHint("Selects \(shown.label). Long press for \(Self.extraTools.map(\.label).joined(separator: ", ")).")
        .accessibilityAddTraits(selected != nil ? .isSelected : [])
        .accessibilityActions {
            ForEach(Self.extraTools, id: \.self) { tool in Button(tool.label) { editor.selectTool(tool) } }
        }
        .largeContentViewer()
        // The tools' own keys (2, S, N, L) keep working while they share this button.
        .background {
            HStack {
                ForEach(Self.extraTools, id: \.self) { tool in Button(tool.label) { editor.selectTool(tool) }.toolKeyboardShortcut(tool) }
            }.hidden().accessibilityHidden(true)
        }
        .popover(isPresented: Binding(get: { optionsTool.map { Self.extraTools.contains($0) } ?? false },
                                      set: { if !$0 { optionsTool = nil } })) { optionsPanel }
    }

    private var optionsPanel: some View {
        // A phone in landscape is too short for the whole panel.
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Done") { optionsTool = nil }.buttonStyle(.mPlain).accessibilityIdentifier("toolOptionsDone")
            }
            .padding(.horizontal, 16).padding(.top, 14)
            ScrollView { AnyToolPopup(editor: editor, tool: editor.tool).frame(maxWidth: 360) }
        }
        .dynamicTypeSize(typeSize)
        .presentationDetents([.medium, .large])
        .presentationBackground(DS.token.surfaceRaised)
        .presentationCompactAdaptation(.sheet)
    }

    /// Record (mic) like Goodnotes; the recordings button shows only when there are recordings.
    @ViewBuilder private func audioButtons(size: CGSize) -> some View {
        let audio = editor.audio
        let recording = audio.recordingSince != nil
        Button { audio.toggleRecording() } label: { glyph(recording ? "stop.circle.fill" : "mic", size: size) }
            .buttonStyle(.plain).foregroundStyle(recording ? .red : .primary)
            .accessibilityLabel(recording ? "Stop recording" : "Record audio").accessibilityIdentifier("recordButton")
            .largeContentViewer()
        if !audio.recordings.isEmpty {
            Button { audio.showList = true } label: {
                glyph("waveform", size: size)
                    .overlay(alignment: .topTrailing) {
                        Text("\(audio.recordings.count)").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 4).background(Color.accentColor, in: Capsule()).offset(x: 2, y: 2)
                    }
            }.buttonStyle(.plain)
                .accessibilityLabel("Recordings").accessibilityValue("\(audio.recordings.count)").accessibilityIdentifier("recordingsButton")
                .largeContentViewer()
        }
    }
}

extension View {
    /// A long press at accessibility text sizes shows the button's label large (Apple's pattern for bars that can't grow).
    func largeContentViewer() -> some View { accessibilityShowsLargeContentViewer() }
    func toolKeyboardShortcut(_ tool: EditorTool) -> some View {
        paneShortcut(KeyEquivalent(tool.shortcut), modifiers: [])
    }
}
#endif
