import MarginCore
import SwiftUI

// The one "+" of the library (THE-152): on Home, on a folder's page and in the sidebar. A press shows the options at
// once; a second press right after it (a double-click) makes a quick note instead. The options hang in the window, not
// in a system popover: a popover that is still opening takes the second press, and it can stay behind when the
// new note replaces the page its button was on.

/// The options of "+" are showing.
struct NewMenu: Equatable {
    /// The button they belong to, in the window.
    let button: CGRect
    let opened = ContinuousClock.now
}

/// "+ New", or only the "+" where there is no room for the word.
struct NewButton: View {
    var iconOnly = false
    /// The "+" as the page's one blue button.
    var filled = false
    /// Gets the button's place in the window.
    let press: (CGRect) -> Void
    @State private var frame = CGRect.zero
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        Group {
            let button = Button("New", systemImage: "plus") { press(frame) }
            if iconOnly && filled {
                button.labelStyle(.iconOnly).buttonStyle(.mPrimary).fixedSize()
            } else if iconOnly {
                button.labelStyle(.iconOnly).buttonStyle(MToolButtonStyle(size: metrics.isMac ? .compact : .regular))
            } else {
                button.buttonStyle(.mPrimary).fixedSize()
            }
        }
        // Counts both taps itself: the button can drop the second of two very fast ones. `pressNew` ignores the repeat.
        .simultaneousGesture(TapGesture(count: 2).onEnded { press(frame) })
        .help("New (double-click for a quick note)")
        .accessibilityHint("Shows what you can make or import")   // not the help text: with VoiceOver a double tap is one press
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}

extension LibraryView {
    func pressNew(_ button: CGRect) {
        // A third press in a row still finds the button, on its way out, and would open the options over the new note.
        // On a busy device it is handled long after it was made, so the time alone doesn't tell: with a document open and
        // the sidebar folded away no "+" is on screen.
        if session.editor != nil, sidebarCollapsed(workspaceSize) { return }
        if let quickNoteMade, quickNoteMade.duration(to: .now) < .seconds(Self.doubleClick) { return }
        guard let menu = newMenu else {
            afterNewMenu = nil
            newMenu = NewMenu(button: button)
            return
        }
        newMenu = nil
        if menu.opened.duration(to: .now) < .seconds(Self.doubleClick) {
            quickNoteAction()
            quickNoteMade = .now
        }
    }

    private static var doubleClick: TimeInterval {
        #if os(macOS)
        NSEvent.doubleClickInterval
        #else
        0.5
        #endif
    }

    var newMenuOverlay: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let menu = newMenu {
                    let window = proxy.frame(in: .global)
                    // The button is left out, so it takes the second press itself. Covering it lost a fast one, which
                    // fell between the button and a layer that was just coming in.
                    Color.clear
                        .contentShape(Around(hole: menu.button.insetBy(dx: 0, dy: -2).offsetBy(dx: -window.minX, dy: -window.minY)), eoFill: true)
                        .onTapGesture { newMenu = nil }
                        .background { Button("Close menu") { newMenu = nil }.keyboardShortcut(.escape, modifiers: []).hidden() }
                        .accessibilityHidden(true)
                        .transition(DS.motion.fade)   // takes no touches once it is leaving
                    let top = menu.button.maxY + 6 - window.minY
                    newOptions
                        .frame(maxHeight: max(0, window.height - top - 24), alignment: .top)
                        .offset(x: max(8, menu.button.maxX - window.minX - 280), y: top)
                        .transition(DS.motion.pop(.topTrailing))
                }
            }
            .onChange(of: proxy.size) { newMenu = nil }   // the button is somewhere else now
        }
        .ignoresSafeArea()
        .onDisappear { newMenu = nil }
    }

    private var newOptions: some View {
        // At large text sizes the rows can be higher than the window.
        ViewThatFits(in: .vertical) {
            newRows
            ScrollView { newRows }
        }
        #if os(macOS)
        .mMenuKeys { newMenu = nil }
        #endif
        .mPanel(cornerRadius: DS.radius.menu, elevation: .popover)
        .accessibilityElement(children: .contain).accessibilityIdentifier("newMenu").accessibilityLabel("New")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { newMenu = nil }
        .onAppear { AccessibilityNotification.ScreenChanged().post() }
        .onDisappear {
            // A sheet asked for while the menu is still leaving would be dropped (as with `syncMenuOverlay`).
            guard let action = afterNewMenu else { return }
            afterNewMenu = nil
            DispatchQueue.main.async { action() }
        }
    }

    private var newRows: some View {
        MPopover {
            let handlers = commandHandlers
            ForEach(Array(CommandMenus.new.enumerated()), id: \.offset) { index, group in
                if index > 0 { DS.token.borderSubtle.frame(height: 1).accessibilityHidden(true) }
                ForEach(group, id: \.self) { id in
                    if let spec = AppCommands.catalog[id], let handler = handlers[id] {
                        MMenuItem(title: spec.title, symbol: spec.symbol) { chooseNew(handler.run) }
                            .accessibilityIdentifier(handler.accessibilityIdentifier(for: spec))
                    }
                }
            }
            #if DEBUG
            fixtureImportButtons.buttonStyle(ChosenRowStyle(choose: chooseNew))
            #endif
        }
    }

    private func chooseNew(_ action: @escaping () -> Void) {
        afterNewMenu = action
        newMenu = nil
    }
}

/// Everything but `hole`, for an even-odd fill.
private struct Around: Shape {
    let hole: CGRect
    func path(in rect: CGRect) -> Path { Path { $0.addRect(rect); $0.addRect(hole) } }
}

#if DEBUG
/// The test fixtures' plain buttons as menu rows.
private struct ChosenRowStyle: PrimitiveButtonStyle {
    let choose: (@escaping () -> Void) -> Void
    func makeBody(configuration: Configuration) -> some View {
        Button { choose(configuration.trigger) } label: { configuration.label.frame(maxWidth: .infinity, alignment: .leading) }
            .buttonStyle(MMenuItemStyle())
    }
}
#endif
