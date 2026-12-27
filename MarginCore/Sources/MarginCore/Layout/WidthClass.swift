/// Layout class by window width, not device or orientation, so Stage Manager windows, split screen and Mac windows
/// all follow the same rules (design plan §10, Figma V3.5 freeze).
///
/// | Class    | Width            | Sidebar                         | Toolbar                                   |
/// |----------|------------------|---------------------------------|-------------------------------------------|
/// | compact  | < 900 pt         | overlay                         | tools + current pen ▾ + overflow "…"      |
/// | regular  | 900 – 1200 pt    | collapsible, hidden in documents | full tools, presets, document actions     |
/// | expanded | > 1200 pt        | persistent or collapsible       | full                                      |
public enum WidthClass: Int, Sendable, Comparable, CaseIterable {
    case compact, regular, expanded

    /// An iPad window below this width gets the iPhone layout instead of the workspace.
    public static let workspaceMinimum: Double = 600
    /// Below this width the layout is compact.
    static let regularMinimum: Double = 900
    /// Above this width the layout is expanded.
    static let expandedMinimum: Double = 1200

    public init(width: Double) {
        if width < Self.regularMinimum {
            self = .compact
        } else if width > Self.expandedMinimum {
            self = .expanded
        } else {
            self = .regular
        }
    }

    public static func < (lhs: WidthClass, rhs: WidthClass) -> Bool { lhs.rawValue < rhs.rawValue }
}
