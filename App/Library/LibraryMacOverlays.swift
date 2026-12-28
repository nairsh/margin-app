#if os(macOS)
import MarginCore
import SwiftUI

/// Sheets drawn inside the Mac window (not native sheets) so they share the design-system motion and show up in
/// window screenshots.
enum LibraryOverlay: Equatable {
    /// N6, the same sheet as on the iPad.
    case newDocument
    case newFolder(parent: UUID?)
    case customize(UUID, icons: Bool)
}

extension LibraryView {
    // MARK: Overlay layer

    @ViewBuilder var macOverlay: some View {
        if let overlay {
            ZStack(alignment: .topLeading) {
                DSScrim(dim: true) { dismissOverlay() }
                overlayBody(overlay)
            }
            .transition(DS.motion.fade)
        }
    }

    @ViewBuilder private func overlayBody(_ current: LibraryOverlay) -> some View {
        switch current {
        case .customize(let id, let icons):
            if let folder = session.library.folder(for: id) {
                MacFolderScreen(session: session, parentID: nil, editing: folder, startOnIcons: icons, close: dismissOverlay)
            }
        case .newFolder(let parent):
            MacFolderScreen(session: session, parentID: parent, editing: nil, close: dismissOverlay)
        case .newDocument:
            NewDocumentSheet(session: session, folderID: folderID, close: dismissOverlay)
                .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DS.token.borderSubtle))
                .mElevation(.sheet)
                // Esc closes: sheets drawn here are not system sheets, so the header's Esc shortcut is not bound.
                .background { Button("Cancel") { dismissOverlay() }.keyboardShortcut(.cancelAction).hidden() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Never over an open one: what was chosen in it would be lost.
    func present(_ next: LibraryOverlay) {
        if overlay == nil { overlay = next }
    }

    private func dismissOverlay() {
        overlay = nil
        session.openCreatedNotebook()
    }
}

/// Folder creation and customising: a full-content screen over the library (ref 101/102).
struct MacFolderScreen: View {
    let session: AppSession
    let parentID: UUID?
    let editing: Folder?
    var startOnIcons = false
    var close: () -> Void
    @State private var name = ""
    @State private var color = Self.palette[Self.defaultIndex]
    /// No glyph by default: a plain folder (ref 101).
    @State private var symbol: String?
    @State private var tab = 0
    @State private var ready = false
    @FocusState private var nameFocused: Bool

    /// 9 columns × 3 tones, row by row (ref 101): seven hues, a grey column, then near-black / white / custom.
    static let palette: [ColorRGBA] = {
        func rgba(_ c: NSColor) -> ColorRGBA {
            let c = c.usingColorSpace(.sRGB) ?? .gray
            return ColorRGBA(r: UInt8(c.redComponent * 255), g: UInt8(c.greenComponent * 255), b: UInt8(c.blueComponent * 255))
        }
        let greys = DS.content.folderGreys.map { rgba(NSColor(white: $0, alpha: 1)) }
        var all: [ColorRGBA] = []
        for (row, tone) in DS.content.folderTones.enumerated() {
            all += DS.content.folderHues.map { rgba(NSColor(hue: $0, saturation: tone.saturation, brightness: tone.brightness, alpha: 1)) }
            all += [greys[row], row == 0 ? rgba(NSColor(white: 0.11, alpha: 1)) : row == 1 ? rgba(.white) : .white]   // last cell of row 3 is the custom picker
        }
        return all
    }()
    static let defaultIndex = 13            // bright blue (ref 101 marks it selected)
    static let customIndex = 26

    private var customColor: Binding<Color> {
        Binding(get: { color.swiftUIColor }, set: { value in
            let c = NSColor(value).usingColorSpace(.sRGB) ?? .gray
            color = ColorRGBA(r: UInt8(c.redComponent * 255), g: UInt8(c.greenComponent * 255), b: UInt8(c.blueComponent * 255))
        })
    }

    var body: some View {
        GeometryReader { proxy in
            // A low window takes the gap above the picture, not the colours at the bottom.
            let artTop = min(DS.metric.folderScreenArtTop, max(DS.space.md, proxy.size.height - DS.metric.folderScreenRest))
            screen(artTop: artTop).frame(width: proxy.size.width, height: proxy.size.height)
        }
        // Esc also closes it while the focus is elsewhere.
        .background { Button("Cancel") { close() }.keyboardShortcut(.cancelAction).hidden() }
        .onAppear {
            guard !ready else { return }
            ready = true
            if let editing { name = editing.name; color = editing.color ?? color; symbol = editing.symbol }
            if startOnIcons { tab = 1 }
            // Once it is in the window: before that the page behind keeps the keyboard.
            DispatchQueue.main.async { nameFocused = true }
        }
    }

    private func screen(artTop: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    DSCircleButton(symbol: "xmark", label: "Cancel", neutral: DS.token.controlActive, action: close)
                    Spacer()
                    Text(editing == nil ? "New Folder" : "Customize").mText(.macBodyEmphasised)
                    Spacer()
                    DSCircleButton(symbol: "checkmark", label: "Done", filled: true, tint: DS.accent.confirmFolder, action: commit)
                        .accessibilityIdentifier("createFolderButton")
                }.padding(.horizontal, DS.metric.contentInset).padding(.top, DS.metric.titlebarSafe)
                DSFolderArt(color: color.swiftUIColor, symbol: symbol, size: DS.metric.folderScreenArt).padding(.top, artTop)
                TextField("Untitled", text: $name).textFieldStyle(.plain).multilineTextAlignment(.center).mText(.macBody)
                    .focused($nameFocused).onSubmit(commit)
                    .frame(maxWidth: DS.metric.folderScreenField.width, minHeight: DS.metric.folderScreenField.height)
                    .background(Capsule().fill(DS.token.controlActive).padding(.vertical, -DS.space.xxs).padding(.horizontal, -DS.space.sm))
                    .padding(.top, DS.metric.folderScreenFieldGap).accessibilityIdentifier("folderNameField")
                MSegmented(["Color", "Icon"], selection: $tab, fillsWidth: true)
                    .frame(width: DS.metric.folderScreenSegment.width)
                    .padding(.top, DS.metric.folderScreenSegmentGap)
                ScrollView {
                    if tab == 0 {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(DS.metric.folderColourCell), spacing: 0), count: 9), spacing: 0) {
                            ForEach(Self.palette.indices, id: \.self) { index in
                                if index == Self.customIndex {
                                    // Rainbow swatch: an invisible system colour well sits on top (ref 101, bottom right).
                                    Circle().fill(AngularGradient(colors: DS.content.rainbow, center: .center))
                                        .frame(width: DS.metric.folderDot, height: DS.metric.folderDot)
                                        .overlay { ColorPicker("Custom color", selection: customColor, supportsOpacity: false).labelsHidden().opacity(0.011) }
                                        .frame(width: DS.metric.folderColourCell, height: DS.metric.folderColourCell)
                                        .accessibilityLabel("Custom color").accessibilityIdentifier("folderColourCustom")
                                } else {
                                    Button { color = Self.palette[index] } label: {
                                        Circle().fill(Self.palette[index].swiftUIColor).frame(width: DS.metric.folderDot, height: DS.metric.folderDot)
                                            .overlay { if color == Self.palette[index] { Image(systemName: "checkmark").font(.system(size: DS.metric.folderDot / 2, weight: .bold)).foregroundStyle(DS.content.onPastel) } }
                                            .frame(width: DS.metric.folderColourCell, height: DS.metric.folderColourCell).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityLabel("Color \(index + 1)").accessibilityIdentifier("folderColour\(index)")
                                        .accessibilityAddTraits(color == Self.palette[index] ? .isSelected : [])
                                }
                            }
                        }
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(DS.metric.folderColourCell + DS.space.sm), spacing: DS.space.sm), count: 9), spacing: DS.space.sm) {
                            ForEach(FolderStyle.symbols, id: \.self) { value in
                                Button { symbol = value } label: {
                                    Image(systemName: value).font(.system(size: DS.metric.glyph)).frame(width: DS.metric.folderColourCell + DS.space.sm, height: DS.metric.folderColourCell + DS.space.sm)
                                        .background(RoundedRectangle(cornerRadius: DS.radius.tool).fill(symbol == value ? DS.token.controlSelected : DS.token.surfaceRaised))
                                }.buttonStyle(.plain).accessibilityLabel(FolderStyle.name(for: value)).accessibilityIdentifier("folderSymbol_\(value)")
                                    .accessibilityAddTraits(symbol == value ? .isSelected : [])
                            }
                        }
                    }
                }.frame(maxWidth: DS.metric.folderScreenMaxWidth).padding(.top, DS.metric.folderScreenGridGap)
                Spacer(minLength: 0)
            }.foregroundStyle(DS.token.textPrimary)
        }
    }

    private func commit() {
        var value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { value = editing?.name ?? "Untitled" }
        do {
            if let editing {
                if value != editing.name { try session.library.renameFolder(editing.id, to: value) }
                try session.library.setFolderAppearance(editing.id, color: color, symbol: symbol)
            } else {
                try session.library.createFolder(name: value, parent: parentID, color: color, symbol: symbol)
            }
            close()
        } catch { session.errorMessage = error.localizedDescription }
    }
}

#endif
