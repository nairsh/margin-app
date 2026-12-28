import SwiftUI

// The app's one dropdown (THE-146), in the look of the editor's "…" menu (Figma N10 `135:19184`): V3.5/Popover with
// `MMenuItem` rows. Use `MMenu` wherever SwiftUI has `Menu`; its content is the same plain Buttons, Toggles and Dividers,
// so one function can fill a dropdown and a system context menu:
//
//     MMenu { Button("Rename", systemImage: "pencil") { … }; MSubmenu("Color") { … } } label: { Text("Edit") }
//         .buttonStyle(.plain)            // how the label looks
//
// - `MSubmenu` for a menu in a menu, `MMenuChoice` for one of several choices (with a checkmark), `MMenuHeader` for a title.
// - Press-and-hold menus (`contextMenu`) and the Mac's menu bar stay the system's.

/// A button that opens a dropdown.
struct MMenu<Content: View, Label: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { label() }
            .accessibilityHint("Opens a menu")
            // The Mac needs the edge to open downwards; the iPad finds the side with room.
            .popover(isPresented: $open, arrowEdge: MPlatformMetrics.current.isMac ? .bottom : nil) {
                MMenuPanel(content: content).presentationCompactAdaptation(.popover)
            }
    }
}

/// What an open menu shows: a card of rows that scrolls when it doesn't fit. `MMenu` puts it in a popover; the "…" menu,
/// with its own header and rows, uses it directly.
struct MMenuPanel<Content: View>: View {
    var width: CGFloat = MPlatformMetrics.current.isMac ? 240 : 280
    /// The iPad keeps a popover on the screen by itself; the Mac doesn't.
    var maxHeight: CGFloat = MPlatformMetrics.current.isMac ? 600 : .infinity
    var identifier = "menuPanel"
    @ViewBuilder let content: () -> Content
    @State private var menu = MMenuState()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mWidthClass) private var widthClass

    /// Large text gets a wider card where the window has room, so titles break less and nothing is cut off at the edges.
    private var fittingWidth: CGFloat {
        #if os(iOS)
        let large = UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
        return large && widthClass != .compact ? max(width, 400) : width
        #else
        return width
        #endif
    }

    var body: some View {
        MPopover(width: fittingWidth) {
            ScrollViewReader { proxy in
                ScrollView {
                    // ponytail: builds every row at once, "Move to Page" too (one per page). A lazy stack can't tell the
                    // popover its height; add one with a fixed height if long lists open slowly.
                    VStack(alignment: .leading, spacing: 0) {
                        if let submenu = menu.submenus.last {
                            MMenuBackRow(title: submenu.title, note: submenu.note) { menu.submenus.removeLast() }
                            Divider()
                            submenu.content()
                        } else {
                            content()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .buttonStyle(MMenuItemStyle(closesMenu: true))
                    .toggleStyle(MMenuToggleStyle())
                }
                .id(menu.submenus.count)   // a submenu starts at its top
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(maxHeight: maxHeight)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(identifier)
                .onChange(of: menu.current) { _, row in if let row { proxy.scrollTo(row) } }
            }
        }
        // The label's own limits don't reach the rows: a one-line toolbar button still opens a menu at the full text size.
        .lineLimit(nil).minimumScaleFactor(1).multilineTextAlignment(.leading)
        #if os(iOS)
        .dynamicTypeSize(DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large)
        #endif
        .environment(\.mMenu, menu)
        .onPreferenceChange(MMenuRowIDs.self) { [menu] rows in MainActor.assumeIsolated { menu.rows = rows } }
        .windowSheet(isMenu: true)   // the page's own Esc and Delete wait while a menu is open
        #if os(iOS)
        .background(MMenuCorners())
        .background { keys }
        #endif
        .presentationBackground(DS.token.surfaceRaised)
        // Without the list, `menu` would hold this view and the view `menu`: the notebook behind it would stay in memory.
        .onAppear { [menu, dismiss] in
            menu.dismiss = { dismiss() }
            #if os(macOS)
            menu.takeKeys()
            #endif
        }
        .onDisappear {
            #if os(macOS)
            menu.releaseKeys()
            #endif
            menu.submenus = []
            menu.runChosen()
        }
    }

    #if os(iOS)
    /// The keyboard, as in a system menu. Key equivalents, not focus: a menu must not end the typing it was opened from.
    private var keys: some View {
        Group {
            Button("Next") { menu.step(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("Previous") { menu.step(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Choose") { menu.pressed = menu.current }.keyboardShortcut(.return, modifiers: [])
            Button("Close") { menu.back() }.keyboardShortcut(.cancelAction)
        }
        .hidden().accessibilityHidden(true)
    }
    #endif
}

/// The open menu, for its rows. nil in a system menu.
@MainActor @Observable final class MMenuState {
    /// `content` is asked again when the menu is drawn, so a submenu that stays open shows new values (the zoom level).
    struct Submenu { let title: String; var note: String? = nil; let content: () -> AnyView }

    var submenus: [Submenu] = []
    /// The enabled rows from top to bottom, the one the arrow keys are on, and the one Return was pressed on.
    fileprivate var rows: [MMenuRowID] = []
    fileprivate var current: UUID?
    fileprivate var pressed: UUID?
    @ObservationIgnored fileprivate var dismiss: () -> Void = {}
    @ObservationIgnored private var chosen: (() -> Void)?

    /// Closes the menu, then runs `action`: a sheet or file picker can't open over a menu that is still there.
    func close(then action: @escaping () -> Void) {
        chosen = action
        dismiss()
    }

    fileprivate func runChosen() {
        guard let action = chosen else { return }
        chosen = nil
        DispatchQueue.main.async(execute: action)
    }

    /// Out of a submenu, or closes the menu.
    fileprivate func back() { if submenus.isEmpty { dismiss() } else { submenus.removeLast() } }

    #if os(macOS)
    @ObservationIgnored private var keyMonitor: Any?
    /// The window the menu was opened from.
    @ObservationIgnored private weak var opener: NSWindow?
    @ObservationIgnored private var hadOpener = false

    /// Until the menu closes, it has the keyboard, as a system menu has. A popover isn't the key window, so key equivalents
    /// in it get nothing: Return went to the text field behind the menu, and in the New Document sheet made a notebook.
    fileprivate func takeKeys() {
        guard keyMonitor == nil else { return }
        opener = NSApp.keyWindow
        hadOpener = opener != nil
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, isOver(event.window) else { return event }
            let typed = event.charactersIgnoringModifiers ?? ""
            if event.modifierFlags.contains(.command) { return isForTheApp(event) ? event : nil }
            switch event.specialKey {
            case .downArrow, .tab: step(1)
            case .upArrow, .backTab: step(-1)
            case .rightArrow: if rows.contains(where: { $0.id == current && $0.opensSubmenu }) { pressed = current }
            case .leftArrow: if !submenus.isEmpty { submenus.removeLast() }
            case .carriageReturn, .enter: pressed = current
            default:
                if event.keyCode == 53 { back() }   // Esc
                else if typed == " " { pressed = current }
            }
            return nil
        }
    }

    /// Quit, hide, hide others, minimise and Settings. Any other shortcut would act on the notebook behind the menu: ⌘⌫
    /// deletes it, ⇧⌘H leaves it.
    private func isForTheApp(_ event: NSEvent) -> Bool {
        // `characters` has the Latin letter on a Cyrillic or Greek keyboard.
        let typed = [event.characters, event.charactersIgnoringModifiers].compactMap { $0?.lowercased() }
        switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
        case .command: return typed.contains { ["q", "h", "m", ","].contains($0) }
        case [.command, .option]: return typed.contains("h")
        default: return false
        }
    }

    /// Another window's keys are its own: a menu can stay behind when its window closes or another one is clicked.
    private func isOver(_ window: NSWindow?) -> Bool {
        guard hadOpener, let window else { return true }
        guard let opener else { return false }   // its window is gone
        return sequence(first: window, next: \.parent).contains { $0 === opener }
    }

    fileprivate func releaseKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
    #endif

    fileprivate func step(_ by: Int) {
        guard !rows.isEmpty else { return }
        guard let index = rows.firstIndex(where: { $0.id == current }) else { current = (by > 0 ? rows.first : rows.last)?.id; return }
        current = rows[(index + by + rows.count) % rows.count].id
    }
}

extension EnvironmentValues {
    @Entry var mMenu: MMenuState? = nil
    @Entry fileprivate var mMenuRowIsCurrent = false
}

#if os(macOS)
extension View {
    /// The keyboard for a menu drawn in the window instead of a popover ("+", the sync menu): the same keys as `MMenu`.
    func mMenuKeys(close: @escaping () -> Void) -> some View { modifier(MMenuKeys(close: close)) }
}

private struct MMenuKeys: ViewModifier {
    let close: () -> Void
    @State private var menu = MMenuState()

    func body(content: Content) -> some View {
        content
            .environment(\.mMenu, menu)
            .onPreferenceChange(MMenuRowIDs.self) { [menu] rows in MainActor.assumeIsolated { menu.rows = rows } }
            .onAppear { menu.dismiss = close; menu.takeKeys() }
            .onDisappear { menu.releaseKeys() }
    }
}
#endif

private struct MMenuRowID: Equatable, Sendable {
    let id: UUID
    let opensSubmenu: Bool
}

private struct MMenuRowIDs: PreferenceKey {
    static let defaultValue: [MMenuRowID] = []
    static func reduce(value: inout [MMenuRowID], nextValue: () -> [MMenuRowID]) { value += nextValue() }
}

/// Makes a row one the arrow keys stop at and Return runs.
private struct MMenuKeyRow: ViewModifier {
    var opensSubmenu = false
    let run: () -> Void
    @State private var id = UUID()
    @Environment(\.mMenu) private var menu
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .environment(\.mMenuRowIsCurrent, menu != nil && menu?.current == id)
            .id(id)
            .preference(key: MMenuRowIDs.self, value: enabled ? [MMenuRowID(id: id, opensSubmenu: opensSubmenu)] : [])
            .onChange(of: menu?.pressed) { _, pressed in
                guard pressed == id else { return }
                menu?.pressed = nil
                run()
            }
    }
}

// MARK: - Rows

/// Figma: MenuItem `32:3932`, `state` Default / Highlighted / Disabled. A 44 pt row (28 pt on Mac) for a menu or a
/// custom popover.
struct MMenuItem: View {
    let title: String
    var symbol: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(MMenuItemStyle())
    }
}

/// `closesMenu`: a plain Button in a menu; the menu closes, then the button runs.
struct MMenuItemStyle: PrimitiveButtonStyle {
    var closesMenu = false
    /// → on the keyboard opens it.
    var opensSubmenu = false
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, closesMenu: closesMenu, opensSubmenu: opensSubmenu) }

    private struct Row: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let closesMenu: Bool
        let opensSubmenu: Bool
        @Environment(\.mMenu) private var menu
        @Environment(\.mMetrics) private var metrics

        var body: some View {
            let destructive = configuration.role == .destructive
            Button(role: configuration.role, action: run) {
                configuration.label
                    .labelStyle(MMenuLabelStyle(destructive: destructive, mac: metrics.isMac))
                    .mText(metrics.isMac ? .macBody : .body)
                    .foregroundStyle(destructive ? DS.token.accentRed : DS.token.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(MMenuRowLook())
            .modifier(MMenuKeyRow(opensSubmenu: opensSubmenu, run: run))
        }

        private func run() {
            if closesMenu, let menu { menu.close { configuration.trigger() } } else { configuration.trigger() }
        }
    }
}

private struct MMenuRowLook: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration) }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.mMenuRowIsCurrent) private var current
        @Environment(\.mMetrics) private var metrics

        var body: some View {
            let mac = metrics.isMac
            configuration.label
                .padding(.horizontal, mac ? 10 : 14)
                .padding(.vertical, mac ? 4 : 8)   // a title over several lines at large text
                .frame(minHeight: mac ? 28 : 44)
                .background(highlighted ? DS.token.controlActive : .clear)
                .opacity(enabled ? 1 : disabledOpacity)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }

        /// Figma "Highlighted": pointer over it, pressed, or on it with the keyboard.
        private var highlighted: Bool { enabled && (hovered || focused || current || configuration.isPressed) }
    }
}

/// Icon (18 pt, `text/secondary`), then the title.
private struct MMenuLabelStyle: LabelStyle {
    let destructive: Bool
    let mac: Bool
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    func makeBody(configuration: Configuration) -> some View {
        // The icon grows with the title, up to twice its size: the title needs the width more.
        let scale = mac ? 1 : min(max(textScale, 1), 2)
        HStack(spacing: mac ? 8 : 12) {
            configuration.icon.font(.system(size: mac ? 13 : 16 * scale))
                .foregroundStyle(destructive ? DS.token.accentRed : DS.token.textSecondary)
                .frame(width: mac ? 16 : 18 * scale, height: mac ? 16 : 18 * scale)
                .accessibilityHidden(true)
            configuration.title
        }
    }
}

/// A switch in a menu; the menu stays open.
private struct MMenuToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let mac = MPlatformMetrics.current.isMac
        Toggle(isOn: configuration.$isOn) {
            configuration.label.labelStyle(MMenuLabelStyle(destructive: false, mac: mac))
                .mText(mac ? .macBody : .body).foregroundStyle(DS.token.textPrimary)
        }
        .toggleStyle(.marginSwitch)
        .padding(.horizontal, mac ? 10 : 14).frame(minHeight: mac ? 28 : 44)
        .modifier(MMenuKeyRow { configuration.isOn.toggle() })
    }
}

/// One of several choices, with a checkmark when it is the current one.
struct MMenuChoice: View {
    let title: String
    var symbol: String? = nil
    /// What the choice looks like (a color, a line, a folder), before its title.
    var preview: AnyView? = nil
    let chosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let preview { preview.accessibilityHidden(true) }
                Group { if let symbol { Label(title, systemImage: symbol) } else { Text(title) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if chosen {
                    Image(systemName: "checkmark").mText(MPlatformMetrics.current.isMac ? .macCaption : .callout)
                        .foregroundStyle(DS.token.accentBlue).accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// What a menu is about, above its rows.
struct MMenuHeader: View {
    let title: String
    var details: [String] = []

    var body: some View {
        let mac = MPlatformMetrics.current.isMac
        VStack(alignment: .leading, spacing: 2) {
            Text(title).mText(mac ? .macBodyEmphasised : .headlineSmall).foregroundStyle(DS.token.textPrimary).lineLimit(2)
            ForEach(details.filter { !$0.isEmpty }, id: \.self) { detail in
                Text(detail).mText(mac ? .macCaption : .caption).foregroundStyle(DS.token.textSecondary).lineLimit(2)
            }
        }
        .padding(.horizontal, mac ? 10 : 14).padding(.top, mac ? 4 : 8).padding(.bottom, mac ? 6 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        Divider()
    }
}

/// A row's icon, title and a line under it that says what is inside.
struct MMenuDetailLabel: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).mText(MPlatformMetrics.current.isMac ? .macCaption : .caption).foregroundStyle(DS.token.textSecondary)
            }
        } icon: { Image(systemName: symbol) }
    }
}

/// A menu in a menu. In a dropdown its rows take the place of the others, under a row that leads back; in a system
/// context menu it is a system submenu.
struct MSubmenu<Content: View>: View {
    private let title: String
    private let symbol: String
    private let detail: String
    private let note: String?
    private let content: () -> Content
    @Environment(\.mMenu) private var menu

    /// `detail`: a line under the title. `note`: beside the title once it is open ("1 of 3"). Dropdowns only.
    init(_ title: String, systemImage: String = "", detail: String = "", note: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        (self.title, symbol, self.detail, self.note, self.content) = (title, systemImage, detail, note, content)
    }

    var body: some View {
        if let menu {
            // Only `content`: this view holds `menu`, and the notebook behind it would stay in memory.
            Button { menu.submenus.append(.init(title: title, note: note) { [content] in AnyView(content()) }) } label: {
                HStack(spacing: 8) {
                    Group {
                        if symbol.isEmpty { Text(title) }
                        else if detail.isEmpty { Label(title, systemImage: symbol) }
                        else { MMenuDetailLabel(title: title, detail: detail, symbol: symbol) }
                    }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").mText(MPlatformMetrics.current.isMac ? .macCaption : .caption)
                        .foregroundStyle(DS.token.textTertiary).accessibilityHidden(true)
                }
            }
            .buttonStyle(MMenuItemStyle(opensSubmenu: true))
            .accessibilityLabel(title)
            .accessibilityHint(detail.isEmpty ? "Opens a submenu" : "Opens a submenu: \(detail)")
        } else if symbol.isEmpty {
            Menu(title, content: content)
        } else {
            Menu(title, systemImage: symbol, content: content)
        }
    }
}

private struct MMenuBackRow: View {
    let title: String
    let note: String?
    let action: () -> Void
    var body: some View {
        let mac = MPlatformMetrics.current.isMac
        Button(action: action) {
            HStack(spacing: 8) {
                Label { Text(title).mText(mac ? .macBodyEmphasised : .bodyMedium) } icon: { Image(systemName: "chevron.left") }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let note { Text(note).mText(mac ? .macCaption : .caption).foregroundStyle(DS.token.textSecondary) }
            }
        }
        .buttonStyle(MMenuItemStyle())
        .accessibilityLabel("Back from \(title)").accessibilityValue(note ?? "")
        .accessibilityIdentifier("menuBack")
    }
}

#if os(iOS)
/// Gives the popover around a menu `DS.radius.menu`: SwiftUI has no setting for it (`presentationCornerRadius` is for
/// sheets) and the system's is 34 pt. Before iOS 26 the system's own, smaller radius stays.
// ponytail: sets the public corner configuration on the system's popover views. If a later iOS draws popovers another way,
// menus fall back to the system radius and `testMenusHaveTheSmallCorner` fails.
private struct MMenuCorners: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Probe() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Probe: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); round() }
        override func layoutSubviews() { super.layoutSubviews(); round() }

        private func round() {
            guard #available(iOS 26.0, *), window != nil else { return }
            let controller = sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
            // Not a sheet: the "…" menu is one in a compact window.
            guard let popover = controller?.activePresentationController as? UIPopoverPresentationController else { return }
            for view in sequence(first: self as UIView, next: \.superview).prefix(while: { $0 !== popover.containerView && !($0 is UIWindow) }) {
                view.cornerConfiguration = .corners(radius: .fixed(DS.radius.menu))
            }
        }
    }
}
#endif
