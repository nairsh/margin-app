import Foundation

/// The Customize toolbar sheet (Figma N9, `136:37742`): which tools and buttons the editor toolbar shows, in what
/// order. The model lives here so `swift test` covers it; the app persists `stored` in UserDefaults
/// (`MarginToolbarLayout`), the same way Customize Home saves `MarginHomeSections`.
///
/// Stored as "+pen,+highlighter,…,+ruler" — every known item once, in order, "+" shown and "-" hidden. An item added
/// in a later version joins at the end (hidden) instead of being lost; an unknown name (from a newer build) is
/// dropped safely. The fixed toolbar buttons (undo, redo, pages, share, "…") are not part of the layout.
public enum ToolbarItem: String, CaseIterable, Sendable, Hashable, Identifiable {
    // Tools (EditorTool raw values, so the toolbar's `tool<Title>` identifiers stay the same).
    case pen, pencil, highlighter, eraser, lasso, shapes, text, sticky, laser
    // Buttons.
    case image
    case selectText, ruler, zoomWindow, addPage, search, audio, recordings, shapesSnap, versionHistory

    public var id: String { rawValue }

    public static let customizeSuggestions: [ToolbarItem] = [.selectText, .ruler, .laser, .zoomWindow, .addPage, .search]

    /// Row title (N9). Short names in the grid: a 82 pt tile holds about nine characters at Caption.
    public var title: String {
        switch self {
        case .pen: "Pen"
        case .pencil: "Pencil"
        case .highlighter: "Highlighter"
        case .eraser: "Eraser"
        case .lasso: "Lasso"
        case .shapes: "Shapes"
        case .text: "Text"
        case .sticky: "Sticky Note"
        case .laser: "Laser"
        case .image: "Image"
        case .selectText: "Select text"
        case .ruler: "Ruler"
        case .zoomWindow: "Zoom window"
        case .addPage: "Add page"
        case .search: "Search"
        case .audio: "Record audio"
        case .recordings: "Recordings"
        case .shapesSnap: "Snap shapes"
        case .versionHistory: "History"
        }
    }

    /// SF Symbol for the tile (Figma draws its own glyphs; SF Symbols stand in, as in the rest of V3.5).
    public var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .pencil: "pencil"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        case .lasso: "lasso"
        case .shapes: "square.on.circle"
        case .text: "textformat"
        case .sticky: "note.text"
        case .laser: "laser.burst"
        case .image: "photo"
        case .selectText: "character.cursor.ibeam"
        case .ruler: "ruler"
        case .zoomWindow: "magnifyingglass.circle"
        case .addPage: "plus.rectangle.portrait"
        case .search: "magnifyingglass"
        case .audio: "mic"
        case .recordings: "waveform"
        case .shapesSnap: "pencil.tip.crop.circle"
        case .versionHistory: "clock.arrow.circlepath"
        }
    }

    /// The order of the default layout and the "More tools" row of the N9 sheet (Figma: Pen, Highlighter, Eraser,
    /// Lasso, Shapes, Text, Image in the toolbar; Select text, Ruler, Laser, Zoom window, Add page, Search as more).
    static let defaultOrder: [ToolbarItem] = [
        .pen, .highlighter, .eraser, .lasso, .shapes, .text, .image,
        .audio, .recordings, .shapesSnap, .versionHistory,
        .addPage, .search,
        .pencil, .sticky, .laser,
        .selectText, .ruler, .zoomWindow,
    ]

    /// Shown in the toolbar on a fresh install.
    public static let defaultShown: Set<ToolbarItem> = [
        .pen, .highlighter, .eraser, .lasso, .shapes, .text, .image,
    ]

    /// Items N9 offers that have no feature behind them yet: shown dimmed "Coming soon", never shown in the toolbar.
    static let comingSoon: Set<ToolbarItem> = [.selectText, .ruler, .zoomWindow]

    /// The items the toolbar can actually draw. Items still in `comingSoon` are left out of `shown`.
    public static func available(_ item: ToolbarItem) -> Bool { !comingSoon.contains(item) }
}

/// An ordered list of on/off items saved as "+a,-b,…" ("+" on, "-" off). Unknown names and duplicates are skipped;
/// items the string doesn't mention join at the end, on when they are in `defaultOn`. Toolbar and Home layouts use it.
public enum ToggleList {
    public static func decode<Item: RawRepresentable & Hashable>(_ stored: String, all: [Item], defaultOn: Set<Item>) -> (order: [Item], enabled: Set<Item>) where Item.RawValue == String {
        var order: [Item] = [], enabled: Set<Item> = []
        for part in stored.split(separator: ",") {
            guard let first = part.first, first == "+" || first == "-", let item = Item(rawValue: String(part.dropFirst())),
                  !order.contains(item) else { continue }
            order.append(item)
            if first == "+" { enabled.insert(item) }
        }
        for item in all where !order.contains(item) {
            order.append(item)
            if defaultOn.contains(item) { enabled.insert(item) }
        }
        return (order, enabled)
    }

    public static func encode<Item: RawRepresentable & Hashable>(_ order: [Item], enabled: Set<Item>) -> String where Item.RawValue == String {
        order.map { (enabled.contains($0) ? "+" : "-") + $0.rawValue }.joined(separator: ",")
    }
}

/// One saved toolbar layout: every known item once, in the person's order, each on or off.
public struct ToolbarLayout: Equatable, Sendable {
    public static let storageKey = "MarginToolbarLayout"
    /// As stored by default: `ToolbarItem.defaultOrder` with `defaultShown` on.
    public static var defaultValue: String { ToolbarLayout().stored }

    /// Every known item, in order (shown and hidden).
    public private(set) var order: [ToolbarItem]
    /// The items switched on ("In the toolbar"); never a coming-soon item.
    private(set) var enabled: Set<ToolbarItem>
    public var showsPenPresets = true

    /// A fresh layout: the default order and the default visible set.
    public init() {
        order = ToolbarItem.defaultOrder
        enabled = ToolbarItem.defaultShown
    }

    /// Decodes the stored string. Empty, unknown names and duplicates are skipped; items the string doesn't mention
    /// join at the end of the order and are on when they are on by default (a layout saved before an item existed
    /// looks like a fresh one, plus the person's own choices). Coming-soon items are never enabled.
    public init(_ stored: String) {
        showsPenPresets = !stored.split(separator: ",").contains("-penPresets")
        (order, enabled) = ToggleList.decode(stored, all: ToolbarItem.defaultOrder, defaultOn: ToolbarItem.defaultShown)
        enabled = enabled.filter(ToolbarItem.available)
    }

    public var stored: String {
        let tools = ToggleList.encode(order, enabled: enabled)
        return showsPenPresets ? tools : tools + ",-penPresets"
    }

    /// What the toolbar draws, in order: the enabled items.
    public var shown: [ToolbarItem] { order.filter(isEnabled) }

    /// How many of `count` tools fit in `width`, leaving `reserved` for what follows them. When not all fit, one place is for
    /// the button that holds the rest. All of them before the toolbar has a width.
    public static func fittingTools(_ count: Int, width: Double, tool: Double, reserved: Double, maximum: Int? = nil) -> Int {
        guard width > 0 else { return min(count, maximum ?? count) }
        let slots = max(1, Int(((width - reserved) / tool).rounded(.down))), most = min(slots, maximum ?? slots)
        return count <= most ? count : max(1, min(most, slots - 1))
    }

    /// The pens a toolbar with room for `count` shows: the first ones, and the one in use in the last place when it isn't
    /// among them. None when fewer than two fit: one button with the pen in use says more then.
    public static func fittingPens<Pen>(_ pens: [Pen], count: Int, isInUse: (Pen) -> Bool) -> [Pen] {
        guard count >= 2 else { return [] }
        var fitting = Array(pens.prefix(count))
        if !fitting.contains(where: isInUse), let used = pens.last(where: isInUse) { fitting[fitting.count - 1] = used }
        return fitting
    }

    /// VoiceOver "Move Up" / "Move Down" in the N9 sheet: swaps a shown item with its neighbour in the toolbar row.
    @discardableResult
    public mutating func swapInRow(_ item: ToolbarItem, by offset: Int) -> Bool {
        let row = shown
        guard let at = row.firstIndex(of: item), row.indices.contains(at + offset),
              let target = order.firstIndex(of: row[at + offset]) else { return false }
        return move(item, to: target)
    }

    /// The N9 "More tools" row: the rest of the items the sheet can add (coming-soon items sit there dimmed), in
    /// the layout's order.
    public var moreTools: [ToolbarItem] { order.filter { !enabled.contains($0) } }

    public func isEnabled(_ item: ToolbarItem) -> Bool { enabled.contains(item) }

    /// Adds or removes an item. Removing the last shown item does nothing: the toolbar always keeps at least one
    /// (the pen stays reachable; Escape on the canvas would otherwise leave no tool).
    @discardableResult
    public mutating func setEnabled(_ item: ToolbarItem, _ on: Bool) -> Bool {
        guard ToolbarItem.available(item), order.contains(item) else { return false }
        if on {
            guard !enabled.contains(item) else { return false }
            enabled.insert(item)
            return true
        }
        guard enabled.contains(item), shown.count > 1 else { return false }
        enabled.remove(item)
        return true
    }

    /// Moves `item` to `index` among all items (clamped).
    @discardableResult
    public mutating func move(_ item: ToolbarItem, to index: Int) -> Bool {
        guard let from = order.firstIndex(of: item) else { return false }
        let target = min(max(index, 0), order.count - 1)
        guard target != from else { return false }
        order.remove(at: from)
        order.insert(item, at: target)
        return true
    }
}
