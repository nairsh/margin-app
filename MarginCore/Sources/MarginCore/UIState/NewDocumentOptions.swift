import Foundation

// The V3.5 "New document" sheet (N6, Figma `136:33869`). Everything the sheet decides lives here: the paper, size,
// orientation, the title and its validation, and the settings the last choice remembers. The sheet in App only
// binds to it. Notebooks are the only document type.

/// The "Size" segments of N6. Portrait sizes; `NewDocumentOptions.pageSize` turns them around.
public enum NewDocumentPaperSize: String, CaseIterable, Codable, Hashable, Sendable {
    case a4, letter, a5, slide

    public var title: String {
        switch self {
        case .a4: "A4"
        case .letter: "Letter"
        case .a5: "A5"
        case .slide: "Slide 16:9"
        }
    }

    /// The page in portrait.
    var portrait: PageSize {
        switch self {
        case .a4: .a4
        case .letter: .letter
        // ISO A5: 148 × 210 mm.
        case .a5: PageSize(width: 419.53, height: 595.28)
        case .slide: PageSize(width: 540, height: 960)
        }
    }

    /// Slide 16:9 is always landscape: the sheet shows Orientation as Landscape while it is chosen.
    public var isWide: Bool { self == .slide }
}

public enum NewDocumentOrientation: String, CaseIterable, Codable, Hashable, Sendable {
    case portrait, landscape

    public var title: String { rawValue.capitalized }
}

public struct NewDocumentOptions: Equatable, Codable, Sendable {
    public var paper: PaperStyle
    public var paperSize: NewDocumentPaperSize
    public var orientation: NewDocumentOrientation
    /// The title as typed. Empty means the dated name of `NewDocumentCreator.defaultTitle` (the field's placeholder).
    public var title = ""

    static let titleLimit = 120

    public init(paper: PaperStyle = .dottedPaper, paperSize: NewDocumentPaperSize = .a4,
                orientation: NewDocumentOrientation = .portrait, title: String = "") {
        self.paper = paper
        self.paperSize = paperSize
        self.orientation = orientation
        self.title = title
        normalize()
    }

    /// The first time: Dotted A4, portrait, no title typed (the field shows its placeholder).
    public static let defaults = NewDocumentOptions()

    // MARK: Derived choices

    /// Orientation as offered for the chosen size: Slide 16:9 has none (always landscape). When it is nil the
    /// Orientation segments are shown as Landscape and fixed.
    public var orientationChoice: NewDocumentOrientation? {
        paperSize.isWide ? nil : orientation
    }

    /// The page the new notebook's first page gets: the size, turned for Landscape. Slide 16:9 is 960 × 540.
    public var pageSize: PageSize {
        let portrait = paperSize.portrait
        return orientationChoice != .portrait ? PageSize(width: portrait.height, height: portrait.width) : portrait
    }

    // MARK: Title

    /// The trimmed title; nil when nothing was typed.
    public var typedTitle: String? {
        let trimmed = title.trimmed
        return trimmed.isEmpty ? nil : String(trimmed.prefix(Self.titleLimit))
    }

    /// A reason the title can't be used, or nil. An empty title is fine: the notebook gets a dated name.
    public var titleProblem: String? {
        guard title.trimmed.count > Self.titleLimit else { return nil }
        return "Use \(Self.titleLimit) characters or fewer."
    }

    /// Whether the sheet's Create button is live: a valid title.
    public var canCreate: Bool { titleProblem == nil }

    // MARK: Normalising, choosing, remembering

    /// Keeps the choices consistent after any change: Slide 16:9 is landscape.
    private mutating func normalize() {
        if paperSize.isWide { orientation = .landscape }
    }

    /// Selecting a size: Slide 16:9 switches to Landscape; another size keeps the current orientation.
    public mutating func select(size: NewDocumentPaperSize) {
        paperSize = size
        normalize()
    }

    /// The stored shape: everything but the title, which is never remembered.
    private enum CodingKeys: String, CodingKey { case paper, paperSize, orientation }

    /// Reads what was stored; anything missing or unknown falls back to its default, so an older or newer
    /// store never fails to decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paper = (try? c.decode(PaperStyle.self, forKey: .paper)) ?? .dottedPaper
        paperSize = (try? c.decode(NewDocumentPaperSize.self, forKey: .paperSize)) ?? .a4
        orientation = (try? c.decode(NewDocumentOrientation.self, forKey: .orientation)) ?? .portrait
        normalize()
    }

    // MARK: Vocabulary

    /// The paper templates the sheet offers, in Figma order: Blank, Dotted, Lined, Squared, Cornell, Music.
    /// (Checklist is a real template in the app, but N6 does not show it.)
    public static let templatePatterns: [PaperStyle.Pattern] = [.blank, .dotted, .lined, .grid, .cornell, .music]

    /// Choosing a template keeps the paper's colours and takes that template's default spacing.
    public mutating func select(_ pattern: PaperStyle.Pattern) {
        guard let style = PaperStyle.catalog.first(where: { $0.pattern == pattern }) else { return }
        paper.pattern = style.pattern
        paper.spacing = style.spacing
    }

    /// What the sheet shows for a template: "Squared" is Figma's name for the app's grid paper.
    public static func name(of pattern: PaperStyle.Pattern) -> String {
        switch pattern {
        case .grid: "Squared"
        default: pattern.rawValue.capitalized
        }
    }
}

/// Remembers the sheet's last settings between openings (template, size, orientation). Stored as JSON in
/// UserDefaults under one key; never the title.
public struct NewDocumentMemory: @unchecked Sendable {
    public static let defaultKey = "MarginNewDocumentOptions"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// What the sheet opens with: the remembered settings, or the defaults (Dotted A4, portrait).
    public func load() -> NewDocumentOptions {
        Self.decode(defaults.data(forKey: Self.defaultKey))
    }

    public static func decode(_ data: Data?) -> NewDocumentOptions {
        data.flatMap { try? JSONDecoder().decode(NewDocumentOptions.self, from: $0) } ?? .defaults
    }

    /// Remembers the settings of the notebook that was just made (its title is dropped).
    public func save(_ options: NewDocumentOptions) {
        guard let data = try? JSONEncoder().encode(options) else { return }
        defaults.set(data, forKey: Self.defaultKey)
    }
}

public extension PaperStyle {
    /// The V3.5 N6 default template: dotted paper (`PaperStyle.Pattern.dotted`).
    static let dottedPaper = PaperStyle(pattern: .dotted)
}

/// Turns the sheet's choices into a notebook through the library's one creation path (`createNotebook`), and
/// remembers the settings that made it. The fast path (the one-tap New Notebook) uses `quickCreate` with the
/// remembered settings: it creates and opens straight away with no sheet.
public enum NewDocumentCreator {
    /// A folder that has gone away since it was chosen falls back to the top level rather than failing the creation.
    @MainActor @discardableResult
    public static func create(_ options: NewDocumentOptions, folderID: UUID?, in library: LibraryStore,
                              memory: NewDocumentMemory? = nil) throws -> NotebookSummary {
        let folder = folderID.flatMap { id in library.folders.contains { $0.id == id } ? id : nil }
        let summary = try library.createNotebook(title: options.typedTitle ?? defaultTitle(folderID: folder, in: library), paper: options.paper, pageSize: options.pageSize,
                                                 coverColor: .black, folderID: folder)
        memory?.save(options)
        return summary
    }

    /// What a notebook nobody named is called: its folder and the day ("Biology · Dec 28"), or "Notebook · Dec 28" at the
    /// top level. A second one that day gets a number (UX-112).
    @MainActor
    public static func defaultTitle(folderID: UUID?, in library: LibraryStore, now: Date = .now, calendar: Calendar = .current,
                                    locale: Locale = .current) -> String {
        let folder = folderID.flatMap { library.folder(for: $0)?.name.trimmed } ?? ""
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
        let name = "\(folder.isEmpty ? "Notebook" : String(folder.prefix(60))) · \(now.formatted(style))"
        let taken = Set(library.notebooks.map(\.title))
        guard taken.contains(name) else { return name }
        var number = 2
        while taken.contains("\(name) (\(number))") { number += 1 }
        return "\(name) (\(number))"
    }

    /// The fast path: a notebook straight away with the last-used settings (Dotted A4 portrait the first time),
    /// placed in `folderID` when given (the folder page's New, an empty folder's New Notebook). A quick note brings a title.
    @MainActor @discardableResult
    public static func quickCreate(title: String = "", folderID: UUID?, in library: LibraryStore, memory: NewDocumentMemory) throws -> NotebookSummary {
        var options = memory.load()
        options.title = title
        return try create(options, folderID: folderID, in: library, memory: memory)
    }
}

// MARK: - Location menu (N6 "Location")

/// One row of the sheet's Location menu.
public struct NewDocumentLocation: Equatable, Identifiable, Sendable {
    /// nil = "Home", the library's top level.
    public let id: UUID?
    public let name: String
    /// How far the row is indented.
    public let depth: Int
}

/// The Location menu's rows, depth first in alphabetical order, each with its indent depth. A folder whose parent
/// is missing is listed at the top level; a cycle can never loop forever.
public enum NewDocumentLocations {
    public static func rows(folders: [Folder]) -> [NewDocumentLocation] {
        let ids = Set(folders.map(\.id))
        let byName: ([Folder]) -> [Folder] = { $0.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        var out = [NewDocumentLocation(id: nil, name: "Home", depth: 0)]
        var seen: Set<UUID> = []
        func add(_ list: [Folder], depth: Int) {
            for folder in byName(list) where seen.insert(folder.id).inserted {
                out.append(NewDocumentLocation(id: folder.id, name: folder.name, depth: depth))
                add(folders.filter { $0.parentID == folder.id }, depth: depth + 1)
            }
        }
        let roots = folders.filter { $0.parentID == nil || !ids.contains($0.parentID!) }
        add(roots, depth: 0)
        add(folders, depth: 0)   // anything only reachable through a cycle (never attached to Home) follows
        return out
    }

    /// The name shown on the Location field: the folder's, or "Home" when nothing is chosen or it no longer exists.
    public static func name(for folderID: UUID?, folders: [Folder]) -> String {
        folders.first { $0.id == folderID }?.name ?? "Home"
    }
}
