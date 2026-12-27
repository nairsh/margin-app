import Foundation

/// The sheets open in one window, the top one last. An alert can only appear over the top one: asked for by a view
/// under a sheet, it stays hidden until the sheet closes (THE-63).
public struct SheetStack: Equatable, Sendable {
    private var open: [UUID] = []

    public init() {}

    public var isEmpty: Bool { open.isEmpty }
    public mutating func opened(_ id: UUID) { if !open.contains(id) { open.append(id) } }
    public mutating func closed(_ id: UUID) { open.removeAll { $0 == id } }

    /// Whether `sheet` (nil: the window itself) is the one place that shows an error now. An error nobody confirmed
    /// before its sheet closed moves to what is under it.
    public func showsErrors(on sheet: UUID?) -> Bool { sheet == open.last }

    /// The one text for everything that failed. The editor and the window often hold the same error.
    public static func errorText(_ errors: [String?]) -> String? {
        var texts: [String] = []
        for case let text? in errors where !texts.contains(text) { texts.append(text) }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }
}
