import MarginCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

// V3.5 base controls (phase 1 of docs/UI/implementation-plan.md). One view or style per Figma component set;
// each carries its node id. Sizes are the Figma iPad values; Mac sizes come from the V3.5 Mac variants where
// Figma has them, and from `MPlatformMetrics` (28 pt controls) where it does not. Colours are `DS.token` only.
//
// Shared state rules (Figma base components, page 2:2): pressed = 0.72 opacity, disabled = 0.40, focus = 2 pt
// `accent/blue` ring outside the shape, hover (pointer) = `control/hover`.

private let pressedOpacity = 0.72
let disabledOpacity = 0.40

// MARK: - ToolButton

/// Figma: V3.5/ToolButton `116:10950`. `state` (Default, Active, Hover, Pressed, Focused, Disabled) comes from
/// `isActive` and the environment; `size` Regular is a 36 pt surface in a 44 pt target, Compact 24 in 28.
struct MToolButton: View {
    enum Size { case regular, compact }

    let symbol: String
    let label: String
    /// An icon from the asset catalog instead of `symbol`.
    var iconAsset: String? = nil
    var isActive = false
    /// nil: Regular on iPad, Compact on Mac.
    var size: Size? = nil
    /// Shown in the tooltip only; VoiceOver reads the plain label.
    var shortcut: String? = nil
    /// The command this icon runs (its V3.5 title is the VoiceOver label; a toggle's active title while on).
    var command: CommandID? = nil
    /// State of a toggle command (e.g. Draw with Finger).
    var active = false
    /// A small arrow in the corner: another tap opens options, as in the editor's toolbar (THE-130).
    var showsOptions = false
    let action: () -> Void
    @Environment(\.mMetrics) private var metrics

    private var voiceOver: String {
        command.flatMap { AppCommands.catalog[$0] }?.title(active: active) ?? label
    }

    var body: some View {
        Button(action: action) { icon.offset(x: showsOptions ? -4 : 0) }
            .buttonStyle(MToolButtonStyle(isActive: isActive, size: size ?? (metrics.isMac ? .compact : .regular)))
            .overlay(alignment: .trailing) {
                if showsOptions { MOptionsArrow() }
            }
            .help(shortcut.map { "\(voiceOver) (\($0))" } ?? voiceOver)
            .accessibilityLabel(voiceOver)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            // B4: the icon keeps its size; at the accessibility text sizes a long press shows it and its name large.
            .accessibilityShowsLargeContentViewer { Label { Text(voiceOver) } icon: { icon } }
            // A checkmark symbol brings the trait with it: "Select, selected".
            .accessibilityRemoveTraits(isActive ? [] : .isSelected)
    }

    @ViewBuilder private var icon: some View {
        if let iconAsset { Image(decorative: iconAsset) } else { Image(systemName: symbol) }
    }
}

struct MToolButtonStyle: ButtonStyle {
    var isActive = false
    var size: MToolButton.Size = .regular
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.mStroke) private var stroke

    func makeBody(configuration: Configuration) -> some View {
        let regular = size == .regular
        let shape = RoundedRectangle(cornerRadius: regular ? 9 : 6)
        configuration.label
            .font(.system(size: regular ? 17 : 14, weight: .regular))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(isActive ? DS.token.accentBlue : DS.token.textSecondary)
            .opacity(enabled ? 1 : 0.35)   // Figma: the icon only, not the surface
            .frame(width: regular ? 36 : 24, height: regular ? 36 : 24)
            .background(fill(pressed: configuration.isPressed), in: shape)
            .overlay {
                if isActive { shape.strokeBorder(DS.token.toolSelectedRing, lineWidth: stroke.toolRingWidth) }
            }
            .mFocusRing(shape)
            .frame(width: regular ? 44 : 28, height: regular ? 44 : 28)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }

    /// `v35/tool/selected-fill` already carries its 14 % (26 % dark) alpha. Figma also sets a 0.14 paint
    /// opacity on top, which would make it nearly invisible; that is treated as a mistake.
    private func fill(pressed: Bool) -> Color {
        if isActive { return DS.token.toolSelectedFill }
        if pressed { return DS.token.controlActive }
        if hovered && enabled { return DS.token.controlHover }
        return .clear
    }
}

// MARK: - Button

/// Figma: Button `32:3919`, `style` Primary / Secondary / Plain. 40 pt high on iPad (hit region 44), 28 on Mac.
struct MButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, plain }
    var kind: Kind = .primary
    @Environment(\.isEnabled) private var enabled
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        let mac = metrics.isMac
        let shape = RoundedRectangle(cornerRadius: mac ? 7 : 10)
        configuration.label
            .mText(mac ? .macBodyEmphasised : .bodyMedium)
            .labelStyle(MButtonLabelStyle())
            .foregroundStyle(foreground)
            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            .multilineTextAlignment(.center)
            .padding(.leading, mac ? 10 : 14).padding(.trailing, mac ? 10 : 16)
            .padding(.vertical, typeSize.isAccessibilitySize ? 6 : 0)
            .frame(minHeight: mac ? 28 : (typeSize.isAccessibilitySize ? 44 : 40))
            .background(background, in: shape)
            .mFocusRing(shape)
            .opacity(!enabled ? disabledOpacity : configuration.isPressed ? pressedOpacity : 1)
            .mPointerHover(shape, enabled: enabled)
            .mHitOutset()
    }

    private var foreground: Color {
        switch kind {
        case .primary: DS.token.textOnAccent
        case .secondary: DS.token.textPrimary
        case .plain: DS.token.accentBlue
        }
    }

    private var background: Color {
        switch kind {
        case .primary: DS.token.accentFill
        case .secondary: DS.token.controlActive
        case .plain: .clear
        }
    }
}

/// Icon and label 6 pt apart, the icon in a 16 pt box (Figma `Show icon`).
private struct MButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 14, weight: .medium)).frame(width: 16, height: 16)
            configuration.title
        }
    }
}

extension ButtonStyle where Self == MButtonStyle {
    static var mPrimary: MButtonStyle { MButtonStyle(kind: .primary) }
    static var mSecondary: MButtonStyle { MButtonStyle(kind: .secondary) }
    static var mPlain: MButtonStyle { MButtonStyle(kind: .plain) }
}

/// Plain content that dims while pressed (Figma pressed state); for buttons that draw their own surface.
struct MPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? pressedOpacity : 1)
            .mPointerHover(RoundedRectangle(cornerRadius: DS.radius.card), enabled: enabled)
    }
}

private extension View {
    /// The system's highlight under an iPad trackpad or mouse pointer, for buttons without a hover fill of their own.
    @ViewBuilder func mPointerHover(_ shape: some Shape, enabled: Bool) -> some View {
        #if os(iOS)
        contentShape(.hoverEffect, shape).hoverEffect(.highlight, isEnabled: enabled)
        #else
        self
        #endif
    }
}

// MARK: - Segmented control

/// Figma: Segment `32:3898` (one item: `selected` × Default / Hover / Focused / Disabled) on the segment track
/// used in the migrated screens (`139:92199`): 34 pt `control/active` track, 2 pt padding and gap, 30 pt items.
/// The one segmented control of the app; icon segments use `symbol` and read `title` to VoiceOver.
struct MSegmented<ID: Hashable>: View {
    struct Item: Identifiable {
        let id: ID
        let title: String
        var symbol: String? = nil
        /// Accessibility identifier (UI tests); defaults to the title, which is what unlabelled items match on.
        var identifier: String? = nil
        /// false = dimmed and not selectable, read as "Coming soon" (a mode with no feature behind it yet).
        var enabled = true
    }

    let items: [Item]
    @Binding var selection: ID
    /// Equal-width segments across the offered width (sidebars, panels). By default the control hugs its labels.
    var fillsWidth = false
    var compactTrack = false
    /// What the pop-up at accessibility sizes says while no item is chosen.
    var noneTitle = ""
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Handoff "Dynamic Type": at accessibility sizes segments become a pop-up, so labels never truncate.
        if typeSize.isAccessibilitySize, items.count > 1 {
            accessibleMenu
        } else {
            segmentRow
        }
    }

    private var selectedItem: Item? { items.first { $0.id == selection } }

    private var segmentRow: some View {
        let track = RoundedRectangle(cornerRadius: metrics.isMac ? 7 : 9)
        return HStack(spacing: 2) {
            ForEach(items) { item in
                let selected = item.id == selection
                Button {
                    withAnimation(DS.motion.quick) { selection = item.id }
                } label: {
                    if let symbol = item.symbol { Image(systemName: symbol) } else { Text(item.title) }
                }
                .buttonStyle(MSegmentStyle(selected: selected, fillsWidth: fillsWidth, compactTrack: compactTrack))
                .accessibilityLabel(item.title)
                .accessibilityIdentifier(item.identifier ?? item.title)
                // Selection, disabled state and the "Coming soon" value come after the style so the style's own
                // button look cannot overwrite the selection trait (a dimmed, not-ready item still reads "Coming soon").
                .disabled(!item.enabled)
                .accessibilityValue(item.enabled ? "" : "Coming soon")
            }
        }
        .padding(2)
        .background(DS.token.controlActive, in: track)
        .mContrastEdge(track)
        .fixedSize(horizontal: !fillsWidth, vertical: true)
    }

    private var accessibleMenu: some View {
        let mac = metrics.isMac
        return MMenu {
            ForEach(items) { item in
                MMenuChoice(title: item.title, chosen: item.id == selection) { selection = item.id }
                .disabled(!item.enabled)
                .accessibilityIdentifier(item.identifier ?? item.title)
                .accessibilityValue(item.enabled ? "" : "Coming soon")
            }
        } label: {
            HStack(spacing: 6) {
                if let symbol = selectedItem?.symbol { Image(systemName: symbol) }
                Text(selectedItem?.title ?? noneTitle).mText(mac ? .macBodyEmphasised : .calloutMedium)
                    .foregroundStyle(DS.token.textPrimary)
                Image(systemName: "chevron.down").font(.system(size: mac ? 9 : 10, weight: .semibold))
                    .foregroundStyle(DS.token.textSecondary)
            }
            .padding(.horizontal, mac ? 10 : 12)
            .frame(minHeight: mac ? 26 : 36)
            .background(DS.token.controlActive, in: RoundedRectangle(cornerRadius: mac ? 7 : 9))
            .contentShape(RoundedRectangle(cornerRadius: mac ? 7 : 9))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(selectedItem?.title ?? noneTitle)
        .accessibilityIdentifier(selectedItem?.identifier ?? selectedItem?.title ?? "segmentedMenu")
    }
}

extension MSegmented where ID == Int {
    /// Index-based segments, e.g. Presets / Custom / History.
    init(_ titles: [String], selection: Binding<Int>, fillsWidth: Bool = false) {
        self.init(items: titles.enumerated().map { Item(id: $0.offset, title: $0.element) },
                  selection: selection, fillsWidth: fillsWidth)
    }
}

private struct MSegmentStyle: ButtonStyle {
    let selected: Bool
    let fillsWidth: Bool
    let compactTrack: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        let mac = metrics.isMac
        let shape = RoundedRectangle(cornerRadius: mac ? 5 : 7)
        configuration.label
            .mText(compactTrack ? (selected ? .captionEmphasis : .caption) :
                   selected ? (mac ? .macBodyEmphasised : .calloutMedium) : (mac ? .macBody : .callout))
            .foregroundStyle(selected ? DS.token.textPrimary : DS.token.textSecondary)
            .lineLimit(1)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .padding(.horizontal, mac || compactTrack ? 10 : 12)
            .padding(.vertical, typeSize.isAccessibilitySize ? 6 : 0)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(minHeight: mac ? 22 : compactTrack ? 24 : 30)
            .background {
                if selected {
                    shape.fill(DS.token.surfaceRaised).mElevation(.card)
                } else if enabled && (hovered || configuration.isPressed) {
                    shape.fill(DS.token.controlHover)
                }
            }
            .mFocusRing(shape)
            // 40 % on the label only: the row's own 0.45 dim can then be stacked on it for a dimmed, not-ready item.
            .opacity(enabled ? 1 : disabledOpacity)
            .mHitOutset()
            .onHover { hovered = $0 }
    }
}

// MARK: - PopUpButton

/// Figma: V3.5/PopUpButton `146:166653` (iPad `146:166648`, Mac `146:166652`), the "All types" filter. `isFiltered`
/// marks a non-default choice (Figma description: shows the type on `control/selected`).
struct MPopUpButton<MenuContent: View>: View {
    let title: String
    var isFiltered = false
    @ViewBuilder let menu: () -> MenuContent
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let mac = metrics.isMac
        let accessible = typeSize.isAccessibilitySize
        let shape = RoundedRectangle(cornerRadius: mac ? 7 : 9)
        MMenu(content: menu) {
            HStack(spacing: 6) {
                Text(title).mText(mac ? .macBody : .callout)
                    .foregroundStyle(isFiltered ? DS.token.accentBlue : DS.token.textPrimary)
                    .lineLimit(accessible ? nil : 1)
                Image(systemName: "chevron.down")
                    .font(.system(size: accessible ? 16 : (mac ? 9 : 10), weight: .semibold))
                    .foregroundStyle(isFiltered ? DS.token.accentBlue : DS.token.textSecondary)
                    .frame(width: accessible ? 20 : (mac ? 11 : 12), height: accessible ? 20 : (mac ? 11 : 12))
                    .accessibilityHidden(true)
            }
            .padding(.leading, mac ? 10 : 12).padding(.trailing, 8)
            .padding(.vertical, accessible ? 10 : 0)
            .frame(minHeight: mac ? 26 : 32)
            .background(isFiltered ? DS.token.controlSelected : DS.token.controlActive, in: shape)
            .mContrastEdge(shape)
            .mFocusRing(shape)
            .mHitOutset()
        }
        .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)   // a long folder name is cut short
        .accessibilityLabel(title)
    }
}

// MARK: - SplitButton

/// Figma: V3.5/SplitButton `146:166661` ("New Notebook ▾"). One 36 pt `accent/fill` pill; the main part runs
/// `action`, the chevron part opens `menu`. Figma draws no separate segments, so each part gets its own hit area.
struct MSplitButton<MenuContent: View>: View {
    let title: String
    /// VoiceOver label of the chevron part.
    var menuLabel = "More options"
    /// Accessibility identifiers for the main part (UI tests). Empty = none.
    var identifier = ""
    var menuIdentifier = ""
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuContent
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let mac = metrics.isMac
        let accessible = typeSize.isAccessibilitySize
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: accessible ? 18 : (mac ? 11 : 13), weight: .semibold))
                        .frame(width: accessible ? 22 : (mac ? 14 : 16), height: accessible ? 22 : (mac ? 14 : 16))
                    Text(title).mText(mac ? .macBodyEmphasised : .calloutMedium)
                        .lineLimit(accessible ? 2 : 1)
                }
                .padding(.leading, mac ? 10 : 12).padding(.trailing, 6)
                .padding(.vertical, accessible ? 6 : 0)
                .frame(maxHeight: .infinity)
                .mHitOutset()
            }
            .buttonStyle(MPressStyle())
            .accessibilityIdentifier(identifier)

            // Figma: #FFFFFF at 45 %, the one hard-coded colour of the component.
            Rectangle().fill(DS.token.textOnAccent.opacity(0.45))
                .frame(width: 1, height: mac ? 14 : 18).accessibilityHidden(true)

            MMenu(content: menu) {
                Image(systemName: "chevron.down").font(.system(size: mac ? 9 : 10, weight: .semibold))
                    .foregroundStyle(DS.token.textOnAccent)
                    .frame(width: 12, height: 12)
                    .padding(.leading, 6).padding(.trailing, 8)
                    .frame(width: 26, height: mac ? 28 : 36)
                    .mHitOutset()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(menuLabel)")
            .accessibilityIdentifier(menuIdentifier)
        }
        .foregroundStyle(DS.token.textOnAccent)
        // Capped height: the main part fills it (`maxHeight: .infinity`), so without a cap the pill grew to whatever
        // height its container offered (the Mac title bar in a top safe-area inset gave it the whole window).
        .frame(minHeight: mac ? 28 : 36, maxHeight: accessible ? nil : (mac ? 28 : 36))
        .background(DS.token.accentFill, in: RoundedRectangle(cornerRadius: mac ? 7 : 10))
        .fixedSize(horizontal: true, vertical: accessible)
    }
}

// MARK: - TagBadge

/// Figma: TagBadge `31:26181`. A 22 pt rounded square in the tag colour with a white symbol (TagSymbol) or a
/// letter fallback, a 1.5 pt white outer edge and a small shadow. Tag colours are fixed in Figma (no variables).
struct MTagBadge: View {
    enum Content {
        case symbol(String)
        case letter(String)
    }

    let color: Color
    let content: Content
    /// 22 pt in cards and pickers, 18 pt in sidebar rows.
    var size: CGFloat = 22

    /// Figma tag colours (hard-coded there, the same in every mode) with their TagSymbol.
    enum Palette {
        static let red = Color(red: 0xE5 / 255, green: 0x48 / 255, blue: 0x4D / 255)      // exclaim
        static let blue = Color(red: 0x2F / 255, green: 0x6F / 255, blue: 0xEB / 255)     // lecture
        static let orange = Color(red: 0xE8 / 255, green: 0x83 / 255, blue: 0x3A / 255)   // review
        static let yellow = Color(red: 0xF5 / 255, green: 0xB7 / 255, blue: 0x00 / 255)   // star
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7 * size / 22)
        ZStack {
            shape.fill(color)
            switch content {
            case .symbol(let name):
                Image(systemName: name).font(.system(size: 11 * size / 22, weight: .bold)).frame(width: 14, height: 14)
            case .letter(let letter):
                Text(letter.prefix(1).uppercased()).font(.custom(MTextStyle.family, size: 12 * size / 22).weight(.semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .overlay(shape.inset(by: -1.5).strokeBorder(.white, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
        .accessibilityHidden(true)   // the tag name next to it is what VoiceOver reads
    }
}

/// A tag by its name: a dot in its colour on a small `surface/raised` pill. One letter can mean several tags (UX-100).
struct MTagPill: View {
    let tag: Tag
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(TagPalette.color(for: tag).swiftUIColor).frame(width: 7, height: 7)
            Text(tag.name.count > 16 ? tag.name.prefix(15) + "…" : tag.name[...]).mText(.caption).foregroundStyle(DS.token.textPrimary).lineLimit(1)
        }
        .modifier(MPillLook())
        .accessibilityElement(children: .ignore).accessibilityLabel("Tag \(tag.name)")
    }
}

/// The first `limit` tags by name, then how many more.
struct MTagPills: View {
    let tags: [Tag]
    let limit: Int
    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: 4) {
                ForEach(tags.prefix(limit)) { MTagPill(tag: $0) }
                if tags.count > limit {
                    Text("+\(tags.count - limit)").mText(.caption).foregroundStyle(DS.token.textSecondary).fixedSize()
                        .modifier(MPillLook())
                        .accessibilityLabel("\(tags.count - limit) more tags")
                }
            }
        }
    }
}

private struct MPillLook: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 6).frame(minHeight: 20)
            .background(DS.token.surfaceRaised, in: Capsule())
            .overlay(Capsule().strokeBorder(DS.token.borderSubtle))
    }
}

/// The folder a document is in, where a page shows documents of every folder.
struct MFolderName: View {
    let name: String
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "folder").imageScale(.small).accessibilityHidden(true)
            Text(name).lineLimit(1)
        }
        .mText(.caption).foregroundStyle(DS.token.textSecondary)
        .accessibilityElement(children: .ignore).accessibilityLabel("in \(name)")
    }
}

/// The star of a favorite, the same filled one on cards, rows and tiles.
struct MFavoriteStar: View {
    var body: some View {
        Image(systemName: "star.fill").imageScale(.small).mText(.caption).foregroundStyle(DS.workspace.star).accessibilityLabel("Favorite")
    }
}

// MARK: - SearchField

/// Figma: SearchField `81:4771`, `state` Default / Focused. 38 pt `surface/raised` field; focus draws a 2 pt
/// `accent/blue` ring inside the edge.
struct MSearchField: View {
    @Binding var text: String
    var prompt = "Search"
    /// Accessibility identifier for the text field itself (UI tests).
    var identifier: String? = nil
    /// Focus the field when it appears (the R4 search page's sidebar field).
    var autofocus = false
    var onSubmit: () -> Void = {}
    /// Text at the trailing edge, before the clear button (the find bar's "2 of 5"). Nil shows nothing.
    var count: String? = nil
    var countIdentifier: String? = nil
    /// Bump to focus the field again while it is already on screen (⌘F in an open find bar).
    var focusRequest = 0
    var inlineFind = false
    /// Grey, for a field on a white sheet, where the white one can't be seen.
    var filled = false
    @FocusState private var focused: Bool
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mStroke) private var stroke

    var body: some View {
        let mac = metrics.isMac
        let accessible = typeSize.isAccessibilitySize
        let shape = RoundedRectangle(cornerRadius: mac ? 7 : 10)
        HStack(spacing: mac ? 6 : 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: accessible ? 20 : (mac ? 12 : 15), weight: .medium))
                .foregroundStyle(DS.token.textSecondary)
                .frame(width: accessible ? 24 : (mac ? 14 : 18), height: accessible ? 24 : (mac ? 14 : 18))
                .accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(DS.token.textTertiary))
                .textFieldStyle(.plain)
                .mText(mac ? .macBody : .callout)
                .foregroundStyle(DS.token.textPrimary)
                .focused($focused)
                .submitLabel(.search)
                .onSubmit(onSubmit)
                .accessibilityLabel(prompt)
                .accessibilityIdentifier(identifier ?? "searchField")
                .onAppear { if autofocus { takeFocus() } }
                .onChange(of: focusRequest) { _, _ in takeFocus() }
            if let count {
                Text(count).mText(mac ? .macCaption : .caption).foregroundStyle(DS.token.textSecondary).monospacedDigit()
                    .lineLimit(1).fixedSize()
                    .accessibilityIdentifier(countIdentifier ?? "searchCount")
            }
            if !text.isEmpty {
                Button {
                    text = ""
                    if inlineFind { focused = true }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(DS.token.textTertiary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, mac ? 8 : 10)
        .padding(.vertical, accessible ? 8 : 0)
        .frame(minHeight: mac ? 28 : inlineFind ? 32 : 38)
        .background(inlineFind || filled ? DS.token.controlActive : DS.token.surfaceRaised, in: shape)
        .mContrastEdge(shape)
        .overlay { if focused && !inlineFind { shape.strokeBorder(DS.token.accentBlue, lineWidth: stroke.focusRingWidth) } }
        .contentShape(shape)
        .onTapGesture { focused = true }
    }

    private func takeFocus() {
        focused = true
        #if os(iOS)
        guard inlineFind else { return }
        // The words of the last find are selected, so typing replaces them. (A Mac text field does that by itself.)
        let kept = text
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            selectAll(kept)
            // A menu that is still closing (Find in Document) takes the keyboard back.
            try? await Task.sleep(for: .milliseconds(400))
            guard !focused else { return }
            focused = true
            try? await Task.sleep(for: .milliseconds(60))
            selectAll(kept)
        }
        #endif
    }

    #if os(iOS)
    private func selectAll(_ kept: String) {
        guard focused, !kept.isEmpty, text == kept else { return }
        UIApplication.shared.sendAction(#selector(UIResponderStandardEditActions.selectAll(_:)), to: nil, from: nil, for: nil)
    }
    #endif
}

// MARK: - Chip

/// Figma: R4 Search filter chip (`136:29573`, "All / Handwriting / Typed / PDF text / Titles"). A 32 pt capsule:
/// `text/primary` fill with `text/on-accent` label when selected, `control/active` otherwise.
struct MChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let mac = metrics.isMac
        let accessible = typeSize.isAccessibilitySize
        Button(action: action) {
            Text(title).mText(mac ? .macBody : .callout)
                .foregroundStyle(selected ? DS.token.textOnAccent : DS.token.textPrimary)
                .lineLimit(accessible ? nil : 1)
                .padding(.horizontal, mac ? 10 : 12)
                .padding(.vertical, accessible ? 6 : 0)
                .frame(minHeight: mac ? 24 : 32)
                .background(selected ? DS.token.textPrimary : DS.token.controlActive, in: Capsule())
                .contentShape(Capsule())
                .mFocusRing(Capsule())
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("searchChip_\(title)")
    }
}

// MARK: - SectionLabel

/// Figma: SectionLabel `32:3935`. Uppercase 11 pt label in `text/tertiary` above a group of rows.
struct MSectionLabel: View {
    let title: String
    var body: some View {
        Text(title).mText(.sectionLabel).foregroundStyle(DS.token.textTertiary).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Popover and Sheet

extension View {
    /// The opaque raised surface of popovers and sheets (not glass, per the V3.5 freeze).
    func mPanel(cornerRadius: CGFloat, elevation: MElevation) -> some View {
        background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: cornerRadius)).mElevation(elevation)
    }
}

/// Figma: V3.5/Popover `119:1199`. 280 pt wide column of rows (usually `MMenuItem`) with 6 pt top and bottom
/// padding. `.mPanel(cornerRadius: DS.radius.popover, elevation: .popover)` draws it as a stand-alone panel (custom overlays).
struct MPopover<Content: View>: View {
    var width: CGFloat = 280
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.vertical, 6)
            .frame(width: width)
    }
}

/// Figma: SheetHeader `83:102794`, `subtitle` false (40 pt) / true (64 pt). Cancel (Plain button) on the leading
/// side, the confirm action (Primary) on the trailing side, the title centred on the sheet.
struct MSheetHeader: View {
    let title: String
    var subtitle: String? = nil
    var cancelTitle = "Cancel"
    /// nil hides Cancel (Figma `Cancel` = false).
    var cancel: (() -> Void)? = nil
    var confirmTitle = "Done"
    var confirmDisabled = false
    var confirm: (() -> Void)? = nil
    /// Accessibility identifiers for the two buttons (UI tests). Empty = none.
    var cancelIdentifier = ""
    var confirmIdentifier = ""
    /// Return presses the blue button. Off for a page with fields where Return ends the typing.
    var confirmOnReturn = true
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mPhoneLayout) private var phoneLayout

    var body: some View {
        let mac = metrics.isMac
        Group {
            if typeSize.isAccessibilitySize {
                // Long titles and button labels stack rather than shrink or truncate at AX sizes.
                VStack(alignment: .leading, spacing: 12) {
                    titleBlock(mac: mac).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 12) {
                        cancelButton
                        Spacer(minLength: 8)
                        confirmButton
                    }
                }
            } else {
                HStack(spacing: 8) {
                    // The stacks keep their half when a button is missing, so the title stays in the middle. A narrow sheet shortens
                    // the title, not the buttons.
                    HStack(spacing: 0) { cancelButton }.fixedSize(horizontal: phoneLayout, vertical: false)
                        .frame(maxWidth: phoneLayout ? nil : .infinity, alignment: .leading)
                    titleBlock(mac: mac).frame(maxWidth: phoneLayout ? .infinity : nil).layoutPriority(phoneLayout ? 0 : 1)
                    HStack(spacing: 0) { confirmButton }.fixedSize(horizontal: phoneLayout, vertical: false)
                        .frame(maxWidth: phoneLayout ? nil : .infinity, alignment: .trailing)
                }
            }
        }
        .frame(minHeight: subtitle == nil ? (mac ? 28 : 40) : (mac ? 40 : 64))
    }

    @ViewBuilder private var cancelButton: some View {
        if let cancel {
            Button(cancelTitle, action: cancel).buttonStyle(.mPlain).keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(cancelIdentifier)
        }
    }

    @ViewBuilder private var confirmButton: some View {
        if let confirm {
            if cancel == nil {
                // Only closes the sheet, so it is plain text: a blue button in the sheet itself stays the only one.
                Button(confirmTitle, action: confirm).buttonStyle(.mPlain)
                    .disabled(confirmDisabled).keyboardShortcut(confirmOnReturn ? .defaultAction : .cancelAction)
                    .accessibilityIdentifier(confirmIdentifier)
            } else {
                Button(confirmTitle, action: confirm).buttonStyle(.mPrimary)
                    .disabled(confirmDisabled).keyboardShortcut(confirmOnReturn ? .defaultAction : nil)
                    .accessibilityIdentifier(confirmIdentifier)
            }
        }
    }

    private func titleBlock(mac: Bool) -> some View {
        VStack(spacing: 0) {
            Text(title).mText(subtitle == nil ? (mac ? .macBodyEmphasised : .headline) : (mac ? .macBodyEmphasised : .bodyMedium))
                .foregroundStyle(DS.token.textPrimary)
            if let subtitle {
                Text(subtitle).mText(mac ? .macCaption : .caption).foregroundStyle(DS.token.textSecondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3).fixedSize(horizontal: false, vertical: true)   // "from Exam and School"
            }
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Figma: V3.5/Sheet `119:1221`. A header and a body (12 pt rows) with 16 pt top and 24 pt side and bottom
/// padding.
struct MSheet<Header: View, Content: View>: View {
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header()
            VStack(alignment: .leading, spacing: 12, content: content)
        }
        .padding(.top, 16).padding([.horizontal, .bottom], 24)
    }
}

// MARK: - Small grids

/// A few cells in equal columns, `cell` wide or sharing the width. For pop-ups and sheets: `LazyVGrid` takes its cells away
/// as soon as one starts to close, so it fades out empty.
struct EvenGrid: Layout {
    let columns: Int
    var cell: CGFloat?
    let spacing: CGFloat

    private func column(_ width: CGFloat?, _ subviews: Subviews) -> CGFloat {
        if let cell { return cell }
        if let width, width.isFinite { return max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)) }
        return subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    }
    private func rowHeights(_ column: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)].map { $0.sizeThatFits(.init(width: column, height: nil)).height }.max() ?? 0
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let column = column(proposal.width, subviews), heights = rowHeights(column, subviews)
        return CGSize(width: column * CGFloat(columns) + spacing * CGFloat(columns - 1), height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = column(bounds.width, subviews), heights = rowHeights(column, subviews)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            for index in row * columns..<min((row + 1) * columns, subviews.count) {
                let x = bounds.minX + CGFloat(index - row * columns) * (column + spacing) + column / 2
                subviews[index].place(at: CGPoint(x: x, y: y + height / 2), anchor: .center, proposal: .init(width: column, height: height))
            }
            y += height + spacing
        }
    }
}

// MARK: - Toast

/// Figma: V3.5/Toast `119:1267`. A dark pill with a message and an optional action. `.mToast` shows it.
struct MToast: View {
    let message: String
    var actionTitle: String? = nil
    var actionIdentifier = ""
    var action: () -> Void = {}
    var iconAsset: String? = nil
    /// A small close button: VoiceOver and Switch Control need a way to clear a toast that stays.
    var dismiss: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: iconAsset == nil ? 14 : 10) {
            if let iconAsset {
                WSAsset(iconAsset).frame(width: 18, height: 18)
                    .foregroundStyle(DS.token.textOnAccent).accessibilityHidden(true)
            }
            Text(message).mText(iconAsset == nil ? .callout : .calloutMedium).foregroundStyle(DS.token.textOnAccent)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle {
                // Figma fills the action with `surface/paper` (#FFFFFF in Light) under white text, which cannot be
                // read. A translucent white chip is used instead (owner decision, 17 Dec 2026).
                Button(actionTitle, action: action)
                    .buttonStyle(MPressStyle())
                    .mText(.calloutMedium).foregroundStyle(DS.token.textOnAccent)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(DS.token.textOnAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: DS.radius.button))
                    .mHitOutset()
                    .accessibilityIdentifier(actionIdentifier)
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.token.textOnAccent.opacity(0.7)).frame(width: 16, height: 16)
                }
                .buttonStyle(MPressStyle()).mHitOutset().accessibilityLabel("Dismiss message")
            }
        }
        .padding(.leading, 16).padding(.trailing, actionTitle == nil && dismiss == nil ? 16 : 8).padding(.vertical, 8)
        .frame(minHeight: iconAsset == nil ? 50 : 38)
        .background(DS.token.toastBackground, in: RoundedRectangle(cornerRadius: DS.radius.capsule))
        .mElevation(.popover)
        .accessibilityElement(children: .contain)
    }
}

/// One toast for `.mToast`.
struct MToastItem {
    /// A repeated message is still a new toast: it is announced again and gets its full time.
    var id = UUID().uuidString
    let message: String
    /// An action (Undo). With VoiceOver or Switch Control on, the toast waits for an answer.
    var actionTitle: String?
    var actionIdentifier = ""
    var action: () -> Void = {}
    var iconAsset: String?
    /// Stays until dismissed: something to know (your changes were kept in a copy), not just a "done".
    var stays = false
    /// false where someone else announces it (`EditorState.takeUnannouncedNotice`: one notice, several views).
    var announces = true
    let identifier: String
}

extension View {
    /// Shows one toast over the bottom edge, with its transition, time-out and VoiceOver announcement. The caller owns
    /// the item; `dismiss` clears it (close button or time up).
    func mToast(_ item: MToastItem?, bottom: CGFloat = 20, dismiss: @escaping () -> Void) -> some View {
        modifier(ToastPresenter(item: item, bottom: bottom, dismiss: dismiss))
    }
}

private struct ToastPresenter: ViewModifier {
    let item: MToastItem?
    let bottom: CGFloat
    let dismiss: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    private var seconds: Double? {
        guard let item, !item.stays, !hovered else { return nil }
        return item.actionTitle != nil && (voiceOver || switchControl) ? nil : TestHooks.current.reset ? 15 : 5   // tests also take a picture first
    }
    private struct Timer: Equatable { let id: String?, seconds: Double? }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                ZStack {
                    if let item {
                        MToast(message: item.message, actionTitle: item.actionTitle, actionIdentifier: item.actionIdentifier,
                               action: item.action, iconAsset: item.iconAsset, dismiss: dismiss)
                            .frame(maxWidth: 560)
                            .onHover { hovered = $0 }
                            .accessibilityIdentifier(item.identifier)
                            .padding(.bottom, bottom).padding(.horizontal, 24)
                            // It leaves by fading: sliding out, it went through the bar below it (UX-078).
                            .transition(.asymmetric(insertion: DS.motion.slide(.bottom), removal: DS.motion.fade))   // a new message takes the old one's place: two would lie on each other
                    }
                }
                .animation(DS.motion.standard, value: item == nil)
            }
            .task(id: Timer(id: item?.id, seconds: seconds)) {
                guard let seconds else { return }
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                dismiss()
            }
            .onChange(of: item?.id, initial: true) {
                hovered = false
                if let item, item.announces { AccessibilityNotification.Announcement(item.message).post() }
            }
    }
}
