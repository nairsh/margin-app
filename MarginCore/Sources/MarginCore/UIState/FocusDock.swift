import Foundation

/// Where the focus-mode floating toolbar docks (Figma V3.5/FloatingToolbar `118:1459`).
/// `horizontal` is the top edge; there is no bottom dock, so the toolbar never covers the
/// page pill or the writing area at the bottom of the page.
public enum FocusDock: String, CaseIterable, Codable, Equatable, Sendable {
    case horizontal
    case leading
    case trailing
    case minimised

    /// The dock as VoiceOver and the dock menu name it.
    public var dockName: String {
        switch self {
        case .horizontal: return "docked at top"
        case .leading: return "docked at leading edge"
        case .trailing: return "docked at trailing edge"
        case .minimised: return "minimised"
        }
    }

    /// Distance from the nearest of the leading, trailing and top edges within which a
    /// drag snaps to that edge. Further away the toolbar keeps its current dock.
    static let snapThreshold: Double = 180
    /// Gap between a docked toolbar and the window edge.
    static let edgeInset: Double = 12

    /// The dock a drag ending at `center` snaps to: the nearest of the leading, trailing
    /// and top edges, when it is within `snapThreshold`. A drag that ends in the middle
    /// (or near the bottom, where there is deliberately no dock) keeps `previous`;
    /// a minimised toolbar dragged out expands to the snapped edge, or to `.horizontal`
    /// when no edge is near.
    public static func snap(center: CGPoint, container: CGSize, previous: FocusDock) -> FocusDock {
        let distances: [(FocusDock, Double)] = [
            (.leading, Double(center.x)),
            (.trailing, Double(container.width) - Double(center.x)),
            (.horizontal, Double(center.y)),
        ]
        let fallback = previous == .minimised ? FocusDock.horizontal : previous
        guard let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 <= snapThreshold else { return fallback }
        return nearest.0
    }

    /// Top-left origin of a toolbar of `toolbarSize` docked in `container`.
    /// A minimised toolbar stays on its expanded dock's edge.
    public func origin(container: CGSize, toolbarSize: CGSize, expandedDock: FocusDock) -> CGPoint {
        let dock = self == .minimised ? expandedDock : self
        let x: Double
        let y: Double
        switch dock {
        case .leading:
            x = Self.edgeInset
            y = (Double(container.height) - Double(toolbarSize.height)) / 2
        case .trailing:
            x = Double(container.width) - Double(toolbarSize.width) - Self.edgeInset
            y = (Double(container.height) - Double(toolbarSize.height)) / 2
        case .horizontal, .minimised:
            x = (Double(container.width) - Double(toolbarSize.width)) / 2
            y = Self.edgeInset
        }
        return CGPoint(
            x: min(max(x, 0), max(0, Double(container.width) - Double(toolbarSize.width))),
            y: min(max(y, 0), max(0, Double(container.height) - Double(toolbarSize.height))))
    }
}

/// The focus toolbar's dock, remembered per device (never synced). `expandedDock` is the
/// last real dock, so expanding a minimised toolbar returns where it was.
public struct FocusToolbarState: Codable, Equatable, Sendable {
    public var dock: FocusDock
    public var expandedDock: FocusDock

    public init(dock: FocusDock = .horizontal, expandedDock: FocusDock = .horizontal) {
        self.dock = dock
        self.expandedDock = expandedDock == .minimised ? .horizontal : expandedDock
    }

    /// Dock to a real edge (also expands a minimised toolbar).
    public mutating func dock(to newDock: FocusDock) {
        dock = newDock
        if newDock != .minimised { expandedDock = newDock }
    }

    public mutating func minimise() {
        if dock != .minimised { expandedDock = dock }
        dock = .minimised
    }

    public mutating func expand() {
        dock = expandedDock
    }

    /// Where a toolbar of `toolbarSize` sits in `container` now.
    public func origin(container: CGSize, toolbarSize: CGSize) -> CGPoint {
        dock.origin(container: container, toolbarSize: toolbarSize, expandedDock: expandedDock)
    }

    /// Decodes a saved state; a dock saved by a newer version falls back to horizontal.
    public init?(rawDock: String?, rawExpandedDock: String?) {
        let saved = rawDock.flatMap(FocusDock.init(rawValue:)) ?? .horizontal
        let savedExpanded = rawExpandedDock.flatMap(FocusDock.init(rawValue:)) ?? (saved == .minimised ? .horizontal : saved)
        self.init(dock: saved, expandedDock: savedExpanded)
    }
}
