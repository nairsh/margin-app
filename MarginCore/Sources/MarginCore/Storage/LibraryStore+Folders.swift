import Foundation

/// Walking the folder tree. `folders` is always a tree: a folder whose parent is gone, or in a loop with it, is at the
/// top level.
extension LibraryStore {
    /// The folder and the ones it is in, outermost first. Empty for the top level or a folder that is gone.
    public func folderPath(to id: Folder.ID?) -> [Folder] {
        guard let folder = id.flatMap(folder(for:)) else { return [] }
        return folderPath(to: folder.parentID) + [folder]
    }

    /// "University › Term 2 › Math"; nil for the top level or a folder that is gone.
    public func folderPathText(to id: Folder.ID?) -> String? {
        let path = folderPath(to: id)
        return path.isEmpty ? nil : path.map(\.name).joined(separator: " › ")
    }

    /// The folder a document in `folderIDs` is shown in first: the first by name.
    public func primaryFolder(in folderIDs: Set<Folder.ID>) -> Folder? {
        folders.filter { folderIDs.contains($0.id) }
            .min { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func childFoldersByName(of parentID: Folder.ID?) -> [Folder] {
        childFolders(of: parentID).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Every folder below `parentID`, depth first in name order, with its depth. The subfolders of a folder that
    /// `isOpen` turns down are left out.
    public func folderTree(below parentID: Folder.ID? = nil, depth: Int = 0, isOpen: (Folder) -> Bool = { _ in true }) -> [(folder: Folder, depth: Int)] {
        var rows: [(folder: Folder, depth: Int)] = []
        for folder in childFoldersByName(of: parentID) {
            rows.append((folder, depth))
            if isOpen(folder) { rows += folderTree(below: folder.id, depth: depth + 1, isOpen: isOpen) }
        }
        return rows
    }
}
