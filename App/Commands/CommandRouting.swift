import MarginCore
import SwiftUI

// The app half of the command map (MarginCore/Commands holds the ids, titles, shortcuts and menu layouts). A view that
// can do something publishes a `CommandHandlers` table: what each command id does here, and whether it is enabled.
// Every menu (context menus, the Mac menu bar, later the title menu, "…" and ⌘K) renders ids from a layout against the
// table, so a command has one title, one symbol and one implementation wherever it appears.

/// What a command does in the current context.
struct CommandHandler {
    var isEnabled = true
    /// State of a toggle command, which picks its title ("Add to Favorites" / "Remove from Favorites").
    var isActive = false
    /// Replaces the catalog identifier where one context needs its own (kept stable for UI tests).
    var identifier: String? = nil
    /// Replaces the catalog title where it names the target ("Move After Page 3").
    var title: String? = nil
    /// Choices shown as a submenu instead of running (a folder's colour).
    var submenu: (() -> AnyView)? = nil
    var run: () -> Void

    /// The control's accessibility identifier: the context's own, else the one the catalog keeps for UI tests, else
    /// "command.<id>". Every control that shows a command uses this.
    func accessibilityIdentifier(for spec: CommandSpec) -> String {
        identifier ?? spec.identifier ?? "command.\(spec.id.rawValue)"
    }
}

struct CommandHandlers {
    private var table: [CommandID: CommandHandler] = [:]

    init() {}

    subscript(id: CommandID) -> CommandHandler? {
        get { table[id] }
        set { table[id] = newValue }
    }

    /// Registers a command. Commands this context cannot run are simply not added: menus leave them out.
    mutating func add(_ id: CommandID, enabled: Bool = true, active: Bool = false, identifier: String? = nil, title: String? = nil,
                      run: @escaping () -> Void) {
        table[id] = CommandHandler(isEnabled: enabled, isActive: active, identifier: identifier, title: title, run: run)
    }

    mutating func addSubmenu<Choices: View>(_ id: CommandID, @ViewBuilder choices: @escaping () -> Choices) {
        table[id] = CommandHandler(submenu: { AnyView(choices()) }, run: {})
    }

    /// `other` wins where both handle an id (the editor over the library for document commands).
    func merging(_ other: CommandHandlers?) -> CommandHandlers {
        guard let other else { return self }
        var result = self
        result.table.merge(other.table) { _, new in new }
        return result
    }

    /// Every command added so far runs only while it is `allowed`.
    mutating func guardEach(_ allowed: @escaping (CommandID) -> Bool) {
        for (id, handler) in table {
            var guarded = handler
            guarded.run = { if allowed(id) { handler.run() } }
            table[id] = guarded
        }
    }

    /// Runs the command if it is registered and enabled. Returns whether it ran.
    @discardableResult func run(_ id: CommandID) -> Bool {
        guard let handler = table[id], handler.isEnabled else { return false }
        handler.run()
        return true
    }

    func isEnabled(_ id: CommandID) -> Bool { table[id]?.isEnabled ?? false }

    /// The ids this context can run now, for the ⌘K palette.
    var available: Set<CommandID> { Set(table.filter(\.value.isEnabled).keys) }
}

enum AppCommands {
    /// The standard catalog plus one command per editor tool, keyed by its single letter.
    static let catalog = CommandCatalog.standard.adding(EditorTool.allCases.map(\.commandSpec))
}

extension EditorTool {
    var commandID: CommandID { .tool(rawValue) }
    var commandSpec: CommandSpec {
        CommandSpec(commandID, label, symbol: symbol, shortcut: KeyShortcut(shortcut), keywords: ["tool"])
    }
}

extension KeyShortcut {
    var keyboardShortcut: KeyboardShortcut {
        let equivalent: KeyEquivalent = switch key {
        case .character(let c): KeyEquivalent(c)
        case .delete: .delete
        case .escape: .escape
        case .tab: .tab
        case .returnKey: .return
        case .leftArrow: .leftArrow
        case .rightArrow: .rightArrow
        case .upArrow: .upArrow
        case .downArrow: .downArrow
        }
        var flags: EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return KeyboardShortcut(equivalent, modifiers: flags)
    }
}

// MARK: - Publishing

extension FocusedValues {
    /// The library's commands, including document commands for the open document (its sheets live there).
    @Entry var marginCommands: CommandHandlers?
    /// Commands only the editor can run (find, page template, zoom). They win over the library's.
    @Entry var marginEditorCommands: CommandHandlers?
}

// MARK: - Rendering

extension View {
    /// The icon colour of a row in a system context menu, where the app's blue accent would colour every icon, also of
    /// rows that are off or delete something. Dropdowns (`MMenu`) colour their own rows.
    func contextMenuIcon(destructive: Bool = false) -> some View {
        tint(destructive ? DS.token.accentRed : DS.token.textPrimary)
    }
}

/// One command as a menu button: the catalog's title and symbol, the context's handler. Nothing when this context
/// cannot run it.
struct CommandButton: View {
    let id: CommandID
    let handlers: CommandHandlers
    /// Binds the catalog shortcut. Only the menu bar does this; context menus would register the key twice.
    var bindsShortcut = false

    var body: some View {
        if let spec = AppCommands.catalog[id], let handler = handlers[id] {
            let identifier = handler.accessibilityIdentifier(for: spec)
            if let submenu = handler.submenu {
                MSubmenu(spec.title, systemImage: spec.symbol ?? "") { submenu() }.accessibilityIdentifier(identifier).contextMenuIcon()
            } else if bindsShortcut, let shortcut = spec.shortcut {
                button(spec, handler).accessibilityIdentifier(identifier)
                    .disabled(!handler.isEnabled).keyboardShortcut(shortcut.keyboardShortcut)
            } else {
                button(spec, handler).accessibilityIdentifier(identifier).disabled(!handler.isEnabled)
            }
        }
    }

    private func button(_ spec: CommandSpec, _ handler: CommandHandler) -> some View {
        Button(handler.title ?? spec.title(active: handler.isActive), systemImage: spec.symbol ?? "",
               role: spec.isDestructive ? .destructive : nil, action: handler.run)
            .contextMenuIcon(destructive: spec.isDestructive)
    }
}

/// A menu layout (sections of ids) against a handler table. Empty sections disappear, so dividers never double up.
/// Groups are split with dividers, not `Section`: iOS menus drop accessibility identifiers inside a Section.
struct CommandMenuContent: View {
    let layout: [[CommandID]]
    let handlers: CommandHandlers

    var body: some View {
        let sections = layout.map { $0.filter { handlers[$0] != nil } }.filter { !$0.isEmpty }
        ForEach(sections.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(sections[index], id: \.self) { id in
                CommandButton(id: id, handlers: handlers)
            }
        }
    }
}
