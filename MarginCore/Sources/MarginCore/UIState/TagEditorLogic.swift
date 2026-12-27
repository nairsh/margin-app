import CoreGraphics
import Foundation

// T1 Tag editor (Figma 137:65577 "Tags sheet"): the rules behind the editor. The view is `TagEditorSheet`
// (App/Library/TagEditor.swift); the store calls below are the same `LibraryStore` calls every other library edit uses,
// so a rename keeps the tag's id (documents stay tagged), a delete writes a tombstone and takes the tag off every
// document and page (sync-safe, ADR-010/015), and a new colour is a stamped tag field.

/// The nine tag colours on the T1 sheet, in Figma order. Tag colours are user content (fixed in every theme, as in
/// Figma; there are no tag variables). A tag written before the sheet (e.g. `.inkBlue`) shows as the nearest colour
/// and is stored as the palette colour on the next save, so the swatch is always selected.
public enum TagPalette {
    public static let colors: [ColorRGBA] = [
        ColorRGBA(r: 0xE5, g: 0x48, b: 0x4D),   // red
        ColorRGBA(r: 0xE8, g: 0x83, b: 0x3A),   // orange
        ColorRGBA(r: 0xF5, g: 0xB7, b: 0x00),   // yellow
        ColorRGBA(r: 0x2D, g: 0xA4, b: 0x4E),   // green
        ColorRGBA(r: 0x14, g: 0xB8, b: 0xA6),   // teal
        ColorRGBA(r: 0x2F, g: 0x6F, b: 0xEB),   // blue (the Figma selected swatch)
        ColorRGBA(r: 0x8E, g: 0x5C, b: 0xF7),   // purple
        ColorRGBA(r: 0xEC, g: 0x48, b: 0x99),   // pink
        ColorRGBA(r: 0x8E, g: 0x8E, b: 0x96),   // grey
    ]

    public static let names = ["Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink", "Gray"]

    /// The Figma selected swatch (blue); also the colour of a tag created without a choice, and of a tag that has
    /// no colour yet.
    public static let defaultColor = colors[5]

    /// The palette colour a tag shows with: its own colour when it is a palette colour, else the nearest palette
    /// colour (no colour = blue).
    public static func color(for tag: Tag) -> ColorRGBA {
        tag.color.map(nearest(to:)) ?? defaultColor
    }

    /// Closest palette colour by squared sRGB distance (red-mean weighted, so greens and blues weigh like people see them).
    private static func nearest(to color: ColorRGBA) -> ColorRGBA {
        var best = defaultColor, bestDistance = Int.max
        for candidate in colors {
            let dr = Int(candidate.r) - Int(color.r), dg = Int(candidate.g) - Int(color.g), db = Int(candidate.b) - Int(color.b)
            let mean = (Int(candidate.r) + Int(color.r)) / 2
            let distance = (2 + mean / 256) * dr * dr + 4 * dg * dg + (2 + (255 - mean) / 256) * db * db
            if distance < bestDistance { best = candidate; bestDistance = distance }
        }
        return best
    }
}

/// One tag as the T1 editor sees it: the tag, how many documents carry it, and whether the open document (when
/// there is one) has it.
public struct TagEditorRow: Identifiable, Hashable, Sendable {
    public var tag: Tag
    /// Documents with this tag.
    public var count: Int
    /// The open document has this tag (marked in the list).
    public var isOnDocument: Bool
    public var id: UUID { tag.id }

    public init(tag: Tag, count: Int, isOnDocument: Bool) {
        self.tag = tag; self.count = count; self.isOnDocument = isOnDocument
    }
}

/// A request to create a tag. Either a new tag with `name` and `color`, or — when `name` matches a live tag (ignoring
/// case, accents and surrounding spaces) — that existing tag, which is what "create" then means (no duplicate tags).
public struct TagCreation: Equatable, Sendable {
    public var tag: Tag
    /// True when `tag` already existed.
    public var merged: Bool
    /// The trimmed name that was typed.
    public var name: String
}

/// The editor's pure rules. State: the document's tags (document mode) or every tag (sidebar mode) is the list.
public enum TagEditorLogic {
    /// A tag name as stored: surrounding spaces and newlines trimmed.
    public static func trim(_ name: String) -> String {
        name.trimmed
    }

    /// Live tags in the order they are listed: by name, A–Z (natural order, case-insensitive). Figma draws the list
    /// in the library's order; name order means a tag never jumps while it is renamed.
    public static func ordered(_ tags: [Tag]) -> [Tag] {
        tags.filter { $0.deletedAt == nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The live tag other than `excluding` that already has `name` (ignoring case, accents and surrounding spaces).
    static func existing(named name: String, in tags: [Tag], excluding id: UUID? = nil) -> Tag? {
        let key = Tag.normalized(name)
        return tags.first { $0.id != id && $0.deletedAt == nil && Tag.normalized($0.name) == key }
    }

    /// What saving a name means for tag `id` (nil = a new tag): no change, a rename, a merge into another tag, a
    /// creation, or an invalid (empty) name. Both a creation and a merge are allowed when the name is valid.
    public static func outcome(for name: String, editing id: UUID?, in tags: [Tag]) -> TagNameOutcome {
        let trimmed = trim(name)
        guard !trimmed.isEmpty else { return .invalid }
        // nil also when the tag was deleted meanwhile: the typed name then becomes a new tag.
        let current = tags.first { $0.id == id && $0.deletedAt == nil }
        if current?.name == trimmed { return .unchanged }
        if let other = existing(named: trimmed, in: tags, excluding: id) { return .merge(into: other) }
        return current == nil ? .create(name: trimmed) : .rename(to: trimmed)
    }

    /// Every live tag for the sidebar's list: each with its document count, the open document's tags marked.
    public static func libraryRows(tags: [Tag], onDocument: Set<UUID>, count: ([UUID]) -> Int) -> [TagEditorRow] {
        ordered(tags).map { TagEditorRow(tag: $0, count: count([$0.id]), isOnDocument: onDocument.contains($0.id)) }
    }

    /// Whether the editor should still be open after a change: the selected tag may have just been deleted (or a new
    /// tag saved), in which case it goes to the first remaining tag, or to "New tag" when none is left.
    public static func selection(after selecting: UUID?, in visible: [Tag]) -> UUID? {
        if let selecting, visible.contains(where: { $0.id == selecting }) { return selecting }
        return visible.first?.id
    }

    /// "1 document" / "2 documents", for the delete confirmation's count.
    public static func documentCountText(_ count: Int) -> String {
        count == 1 ? "1 document" : "\(count) documents"
    }

    /// The delete confirmation's message, with the count of documents the tag is on.
    public static func deleteMessage(tag name: String, documentCount: Int) -> String {
        let usage = documentCount == 0 ? "No documents have “\(name)”."
            : "“\(name)” is on \(documentCountText(documentCount)) and their pages."
        return usage + " Deleting it removes the tag from every document and page, on all your devices. The documents keep everything else. This can't be undone."
    }

    /// The question the delete confirmation asks: "Delete “Exam”?", with the document count when there is one
    /// ("Delete “Exam” from 3 documents?"). A tag not yet saved has no name: "Delete this tag?".
    public static func deleteQuestion(tag name: String?, count: Int) -> String {
        guard let name, !name.isEmpty else { return "Delete this tag?" }
        return count > 0 ? "Delete “\(name)” from \(documentCountText(count))?" : "Delete “\(name)”?"
    }
}

/// What saving a typed name does.
public enum TagNameOutcome: Equatable, Sendable {
    case invalid
    case unchanged
    case rename(to: String)
    /// The name belongs to another live tag: that tag wins (same id, its colour), and the edited tag goes.
    case merge(into: Tag)
    case create(name: String)
}
