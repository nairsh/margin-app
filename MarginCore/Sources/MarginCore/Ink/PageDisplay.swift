import CoreGraphics
import Foundation

/// A page's content together with the revision it belongs to and the area its latest edit changed. One value, so a
/// canvas can never get a new revision or area with old content.
public struct PageSnapshot: Sendable {
    public private(set) var content: PageContent
    /// nil when some strokes are left out (`showing(strokes:)`): the content is then not that of any revision.
    public private(set) var revision: UInt64?
    /// What differs from the revision just before this one; nil = not known.
    public private(set) var dirty: CGRect?

    /// `revision` and `hint` (`NotebookDocument.lastDirtyRect`) must be read together with `content`, with no `await` between.
    public init(content: PageContent, revision: UInt64, hint: (revision: UInt64, rect: CGRect)?) {
        self.content = content
        // Nothing drawn needs the sync stamps, and while a canvas holds them each new stroke copies those of the whole page.
        self.content.sync = nil
        self.revision = revision
        dirty = hint?.revision == revision ? hint?.rect : nil
    }

    /// Audio follow mode: only these strokes (photos and text stay); nil shows everything.
    public func showing(strokes ids: Set<UUID>?) -> PageSnapshot {
        guard let ids else { return self }
        var shown = self
        shown.content.elements = content.elements.filter {
            if case .stroke(let s) = $0 { ids.contains(s.id) } else { true }
        }
        shown.revision = nil
        shown.dirty = nil
        return shown
    }
}

/// Everything besides the photos that decides what a page's tiles look like.
public struct PageDrawing: Sendable {
    public let page: PageInfo
    public let snapshot: PageSnapshot
    /// Left out of the tiles: the text box open in its editor, and a selection being dragged.
    public let hiddenElementIDs: Set<UUID>

    public init(page: PageInfo, snapshot: PageSnapshot, hiddenElementIDs: Set<UUID>) {
        self.page = page
        self.snapshot = snapshot
        self.hiddenElementIDs = hiddenElementIDs
    }

    /// The part to draw again when this follows `old`; nil when the tiles would look the same (e.g. only the page's
    /// date changed). `changedImages`: asset ids whose picture arrived or went.
    public func redrawArea(after old: PageDrawing, changedImages: Set<String> = []) -> CGRect? {
        let whole = CGRect(x: 0, y: 0, width: page.size.width, height: page.size.height)
        guard page.size == old.page.size, page.paper == old.page.paper, page.pdfBacking == old.page.pdfBacking else { return whole }
        let before = old.snapshot.content.elements, after = snapshot.content.elements
        var area: CGRect
        if let dirty = snapshot.dirty, let previous = old.snapshot.revision, snapshot.revision == previous &+ 1 {
            area = dirty   // exactly one edit later: no need to compare the elements
        } else {
            guard let difference = Self.difference(before, after) else { return whole }
            area = difference
        }
        if hiddenElementIDs != old.hiddenElementIDs {
            for (ids, elements) in [(old.hiddenElementIDs.subtracting(hiddenElementIDs), before), (hiddenElementIDs.subtracting(old.hiddenElementIDs), after)] where !ids.isEmpty {
                for element in elements where ids.contains(element.id) { area = area.union(element.bounds.insetBy(dx: -4, dy: -4)) }
            }
        }
        if !changedImages.isEmpty {
            for case .image(let image) in after where changedImages.contains(image.assetID) { area = area.union(image.frame.insetBy(dx: -2, dy: -2)) }
        }
        return area.isNull ? nil : area
    }

    /// The area of every added, removed or changed element (null = none); nil when the drawing order changed.
    private static func difference(_ old: [CanvasElement], _ new: [CanvasElement]) -> CGRect? {
        if old == new { return .null }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let after = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard old.lazy.map(\.id).filter({ after[$0] != nil }).elementsEqual(new.lazy.map(\.id).filter({ before[$0] != nil })) else { return nil }
        var area = CGRect.null
        for (id, element) in before where after[id] != element { area = area.union(element.bounds) }
        for (id, element) in after where before[id] != element { area = area.union(element.bounds) }
        return area.insetBy(dx: -2, dy: -2)
    }
}

/// What one open page view shows: its content and the decoded photos on it. Each pane has its own.
/// Content never waits for photos; photos already held stay until the page no longer uses them.
public struct PageDisplay<Picture> {
    public private(set) var snapshot: PageSnapshot?
    /// Decoded photos by asset id.
    public private(set) var images: [String: Picture] = [:]
    private var waiting: Set<String> = []

    public init() {}

    /// Shows `snapshot` now and returns the asset ids that still need decoding, in drawing order. Asset ids are
    /// content hashes, so a photo held or cached for an id is never out of date.
    public mutating func show(_ snapshot: PageSnapshot, cached: (String) -> Picture?) -> [String] {
        var kept: [String: Picture] = [:], missing: [String] = []
        waiting = []
        for case .image(let image) in snapshot.content.elements where kept[image.assetID] == nil && !waiting.contains(image.assetID) {
            if let ready = images[image.assetID] ?? cached(image.assetID) { kept[image.assetID] = ready }
            else { missing.append(image.assetID); waiting.insert(image.assetID) }
        }
        images = kept
        self.snapshot = snapshot
        return missing
    }

    /// A finished decode. Ignored when the page no longer needs it (the photo was deleted, the page went off screen).
    public mutating func add(_ picture: Picture, for assetID: String) {
        guard waiting.remove(assetID) != nil else { return }
        images[assetID] = picture
    }

    /// Off screen: frees the content and the photos.
    public mutating func clear() { self = PageDisplay() }
}
