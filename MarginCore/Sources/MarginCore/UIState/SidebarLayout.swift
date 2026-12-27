/// What the library's sidebar can show under Home (THE-138). Home itself and Settings always stay.
public enum SidebarItem: String, CaseIterable, Identifiable, Sendable {
    case recents, favorites, folders, tags, smartFolders, trash
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .recents: "Recents"
        case .favorites: "Favorites"
        case .folders: "Folders"
        case .tags: "Tags"
        case .smartFolders: "Smart Folders"
        case .trash: "Recently Deleted"
        }
    }
}

/// The person's sidebar: every item once, in order. An item switched off goes under More.
public struct SidebarLayout: Equatable, Sendable {
    public static var defaultValue: String { SidebarLayout("").stored }
    public private(set) var order: [SidebarItem]
    public private(set) var enabled: Set<SidebarItem>

    /// An item a later version adds shows up, switched on.
    public init(_ stored: String) {
        (order, enabled) = ToggleList.decode(stored, all: SidebarItem.allCases, defaultOn: Set(SidebarItem.allCases))
    }

    public var stored: String { ToggleList.encode(order, enabled: enabled) }
    public var shown: [SidebarItem] { order.filter(enabled.contains) }
    public var more: [SidebarItem] { order.filter { !enabled.contains($0) } }
}
