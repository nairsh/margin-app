import Foundation

public struct Folder: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    /// nil = top level.
    public var parentID: Folder.ID?
    public var createdAt: Date
    public var deletedAt: Date?
    /// Optional so libraries created before folder customisation still decode.
    public var color: ColorRGBA?
    public var symbol: String?
    public var modifiedAt: Date?

    public init(id: UUID = UUID(), name: String, parentID: Folder.ID? = nil, createdAt: Date = .now, color: ColorRGBA? = nil, symbol: String? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.createdAt = createdAt
        self.color = color
        self.symbol = symbol
        self.modifiedAt = createdAt
    }

    /// True if putting `folderID` inside `newParentID` would put a folder inside itself.
    static func wouldCreateCycle(moving folderID: Folder.ID, into newParentID: Folder.ID?, folders: [Folder.ID: Folder]) -> Bool {
        var current = newParentID
        var seen: Set<Folder.ID> = []
        while let id = current {
            if id == folderID { return true }
            // Already-corrupt data (an existing loop) also counts as unsafe.
            guard seen.insert(id).inserted else { return true }
            current = folders[id]?.parentID
        }
        return false
    }
}
