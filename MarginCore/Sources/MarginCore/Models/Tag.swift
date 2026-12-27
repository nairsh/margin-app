import Foundation

public struct Tag: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var color: ColorRGBA?
    /// Tombstone: a deleted tag stays in library.json so a future library sync can propagate the delete.
    /// Readers always ignore dead tag ids (ADR-010).
    public var deletedAt: Date? = nil

    public init(id: UUID = UUID(), name: String, color: ColorRGBA? = nil) {
        self.id = id
        self.name = name
        self.color = color
    }

    /// Tag names are unique ignoring case, accents and surrounding spaces ("Math" == " math ").
    static func isNameTaken<S: Sequence<Tag>>(_ name: String, in tags: S, excluding id: Tag.ID? = nil) -> Bool {
        let key = normalized(name)
        return tags.contains { $0.id != id && normalized($0.name) == key }
    }

    /// The key names are compared by.
    static func normalized(_ name: String) -> String {
        name.trimmed.folded
    }
}
