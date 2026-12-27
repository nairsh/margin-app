import Foundation

// T1 Tag editor (Figma 137:65577 "Tags sheet"): the store-side actions behind the editor, built from the same stamped
// library and notebook writes as every other library edit. The pure rules are in `TagEditorLogic.swift`.
extension LibraryStore {
    /// How many documents (not in Recently Deleted) carry each of `tagIDs`, on the document or on any of its pages.
    /// A tag on several pages counts once.
    public func documentCounts(of tagIDs: [Tag.ID]) -> [Tag.ID: Int] {
        let wanted = Set(tagIDs)
        var counts: [Tag.ID: Int] = [:]
        for s in currentSummaries.values where s.deletedAt == nil {
            for id in s.allTagIDs.intersection(wanted) { counts[id, default: 0] += 1 }
        }
        return counts
    }

    /// Creates a tag, or returns the live tag that already has the name (ignoring case, accents and spaces), which is
    /// the "create" outcome: no duplicates, the typed name resolves to the existing tag.
    @discardableResult
    public func createOrFindTag(name: String, color: ColorRGBA? = nil) throws -> TagCreation {
        try requireLibrary()
        let trimmed = TagEditorLogic.trim(name)
        if let existing = TagEditorLogic.existing(named: trimmed, in: allTags) {
            return TagCreation(tag: existing, merged: true, name: trimmed)
        }
        let tag = try createTag(name: trimmed, color: color ?? TagPalette.defaultColor)
        return TagCreation(tag: tag, merged: false, name: trimmed)
    }

    /// Renames a tag, or merges it into the live tag that already has that name (case-, accent- and
    /// space-insensitive): the other tag wins, and the edited tag is tombstoned and taken off every document and
    /// page. Returns the tag that now carries the name.
    @discardableResult
    public func renameOrMergeTag(_ id: Tag.ID, to name: String) throws -> Tag {
        try requireLibrary()
        let trimmed = TagEditorLogic.trim(name)
        guard !trimmed.isEmpty else { throw StorageError.tagNameTaken(name) }
        guard var tag = allTags.first(where: { $0.id == id && $0.deletedAt == nil }) else {
            return try createOrFindTag(name: trimmed).tag
        }
        if let other = TagEditorLogic.existing(named: trimmed, in: allTags, excluding: id) {
            // Persist first so a later fetch also repairs references from offline devices.
            var aliases = sync.twins
            aliases.tags[id] = other.id
            try sync.setTwins(aliases)
            try applyTagAliases()
            return other
        }
        // Same name, a space or letter case apart: nothing to write (and the stored spelling stays).
        guard Tag.normalized(trimmed) != Tag.normalized(tag.name) else { return tag }
        tag.name = trimmed
        try renameTag(id, to: trimmed)
        return tag
    }

    /// Sets a tag's colour (a palette colour or any colour). Stamped like a rename, so the new colour syncs.
    public func setTagColor(_ id: Tag.ID, _ color: ColorRGBA) throws {
        try update(id) { (tag: inout Tag) in tag.color = color }
    }

    /// The editor's save for one document, in one stamped write: puts tags on it, and takes tags off it and its live
    /// pages. Other tags of the pages stay.
    public func applyTagEdits(to notebookID: UUID, added: [Tag.ID] = [], removed: [Tag.ID] = []) throws {
        try requireLibrary()
        guard summaries[notebookID] != nil else { return }
        try updateNotebook(notebookID) { n in
            n.tagIDs = n.tagIDs.union(added).subtracting(removed)
            for id in removed { n.removeTagFromPages(id) }
        }
    }
}
