import Foundation

/// Copying or moving pages into another notebook (THE-139).
extension NotebookDocument {
    /// Puts copies of `pageIDs` at the end of `target`, in page order and as one undo step there, with their ink, text,
    /// pictures, PDF, template, tags, bookmark and links. The copies have new ids, like pasted ones; links between the pages
    /// point at the copies. Recordings and version history stay behind.
    ///
    /// `moving`: the pages then go to this notebook's Deleted Pages (one undo step), only once `target` is saved: whatever
    /// goes wrong, no page is missing from both. A notebook keeps one page (`StorageError.lastPage`).
    /// Nothing changes when it throws or is cancelled before the end. `progress`: pages read, of how many.
    @discardableResult
    public func sendPages(_ pageIDs: [PageInfo.ID], to target: NotebookDocument, moving: Bool,
                          progress: @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> [PageInfo] {
        guard target !== self, target.notebook.id != notebook.id else { return [] }
        let wanted = Set(pageIDs)
        var contents: [UUID: (revision: UInt64, elements: [CanvasElement])] = [:]
        var assets: [AssetRef.ID: StagedAsset] = [:]
        // Another window, another device or an undo can change a page while the others are read: those are read again.
        while true {
            let pages = notebook.pages.filter { wanted.contains($0.id) }
            guard pages.count == wanted.count else { throw StorageError.pageNotFound(wanted.first { id in !pages.contains { $0.id == id } }!) }
            guard !moving || pages.count < notebook.pages.count else { throw StorageError.lastPage }
            guard let page = pages.first(where: { contents[$0.id]?.revision != pageRevision(for: $0.id) }) else { break }
            let revision = pageRevision(for: page.id)
            let elements = try await loadContentForThumbnail(for: page.id).elements
            for (id, kind) in Self.assets(of: page, elements) where assets[id] == nil {
                guard !target.isDeleted else { throw StorageError.notebookDeleted(target.notebook.id) }
                let from = assetURL(id), package = target.packageURL
                assets[id] = try await Task.detached(priority: .userInitiated) { try Layout.stageAsset(copying: from, kind: kind, in: package) }.value
            }
            try Task.checkCancellation()
            contents[page.id] = (revision, elements)
            progress(contents.count, pages.count)
        }

        // From here on nothing waits, so nothing can come in between.
        let pages = notebook.pages.filter { wanted.contains($0.id) }
        var copies = pages.map(Self.copyInfo)
        let newID = Dictionary(uniqueKeysWithValues: zip(pages, copies).map { ($0.id, $1.id) })
        for i in copies.indices {
            copies[i].bookmark = pages[i].bookmark
            for l in copies[i].links.indices {
                guard copies[i].links[l].target.notebookID == notebook.id, let to = copies[i].links[l].target.pageID.flatMap({ newID[$0] }) else { continue }
                copies[i].links[l].target.notebookID = target.notebook.id
                copies[i].links[l].target.pageID = to
            }
        }
        for (id, asset) in assets {
            // The hash is the name: other bytes than the page asks for would leave a hole in it.
            guard try target.addAsset(asset).id == id else { throw CocoaError(.fileReadCorruptFile) }
        }
        let start = target.notebook.pages.count
        try target.edit(zip(pages, copies).enumerated().map { i, pair in
            .insertPage(pair.1, at: start + i, content: PageContent(pageID: pair.1.id, elements: contents[pair.0.id]!.elements.map { $0.withNewID() }))
        })
        do { try target.save() } catch {
            // Left there, the pages would be saved later after all, and once more for every new try.
            _ = try? target.undo()
            throw error
        }
        if moving { try removePages(pages.map(\.id)) }
        return copies
    }

    private static func assets(of page: PageInfo, _ elements: [CanvasElement]) -> [(AssetRef.ID, AssetRef.Kind)] {
        let images = elements.compactMap { if case .image(let image) = $0 { (image.assetID, AssetRef.Kind.image) } else { nil } }
        return images + (page.pdfBacking.map { [($0.assetID, .pdf)] } ?? [])
    }
}
