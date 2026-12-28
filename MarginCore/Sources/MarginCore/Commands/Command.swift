import Foundation

// One command map (design plan §11–12, handoff recommendation 4): every user action is a command with one id, title,
// symbol and shortcut. Menus, context menus, the Mac menu bar, action bars and the ⌘K palette list command ids; the
// app supplies what each id does in the current context. This file has no UI imports, so the catalog, the menu
// layouts and the palette ranking are tested with `swift test`.

/// A stable command identifier, e.g. `document.rename`. Stable across releases: UI tests, recents and user
/// shortcuts may store it.
public struct CommandID: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }
}

/// A keyboard shortcut, independent of SwiftUI. `display` uses the Mac menu notation (⌃⌥⇧⌘ order).
public struct KeyShortcut: Hashable, Sendable, CustomStringConvertible {
    public enum Key: Hashable, Sendable {
        case character(Character)
        case delete, escape, tab, returnKey, leftArrow, rightArrow, upArrow, downArrow
    }

    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    public let key: Key
    public let modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = []) {
        if case .character(let c) = key { self.key = .character(Character(c.lowercased())) } else { self.key = key }
        self.modifiers = modifiers
    }

    /// `KeyShortcut("e", [.command, .shift])`.
    public init(_ character: Character, _ modifiers: Modifiers = []) { self.init(.character(character), modifiers) }

    public var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case .character(let c): text += c.uppercased()
        case .delete: text += "⌫"
        case .escape: text += "⎋"
        case .tab: text += "⇥"
        case .returnKey: text += "↩"
        case .leftArrow: text += "←"
        case .rightArrow: text += "→"
        case .upArrow: text += "↑"
        case .downArrow: text += "↓"
        }
        return text
    }

    public var description: String { display }
}

/// Everything a menu needs to show a command. What it does lives in the app (`CommandHandler`).
public struct CommandSpec: Sendable, Identifiable {
    public let id: CommandID
    /// Menu title, in the frozen V3.5 terminology ("Add to Favorites", "Move to Recently Deleted", "Share or Export…").
    public let title: String
    /// Label in compact action bars ("Delete", "Favorite"): the same command, shorter (handoff recommendation 4).
    let shortTitle: String?
    /// Title while a toggle command is on ("Remove from Favorites").
    let activeTitle: String?
    /// SF Symbol name.
    public let symbol: String?
    public let shortcut: KeyShortcut?
    public let isDestructive: Bool
    /// Extra words the ⌘K palette matches ("trash", "bin" for Move to Recently Deleted).
    public let keywords: [String]
    /// Accessibility identifier kept stable for UI tests.
    public let identifier: String?
    /// Whether ⌘K lists it. Off for commands that only make sense on a specific item (Restore).
    public let inPalette: Bool

    public init(_ id: CommandID, _ title: String, symbol: String? = nil, shortcut: KeyShortcut? = nil,
                shortTitle: String? = nil, activeTitle: String? = nil, destructive: Bool = false,
                keywords: [String] = [], identifier: String? = nil, inPalette: Bool = true) {
        self.id = id
        self.title = title
        self.shortTitle = shortTitle
        self.activeTitle = activeTitle
        self.symbol = symbol
        self.shortcut = shortcut
        self.isDestructive = destructive
        self.keywords = keywords
        self.identifier = identifier
        self.inPalette = inPalette
    }

    /// The title for the current state of a toggle command.
    public func title(active: Bool) -> String { active ? (activeTitle ?? title) : title }
}
