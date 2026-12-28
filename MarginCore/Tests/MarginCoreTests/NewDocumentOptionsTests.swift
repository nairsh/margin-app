import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// P8c: the V3.5 "New document" sheet's options model (N6, Figma `136:33869`).

@Test func defaultsMatchTheFrame() {
    let options = NewDocumentOptions.defaults
    #expect(options.paper.pattern == .dotted)
    #expect(options.paper == PaperStyle(pattern: .dotted))   // the frame's colours too
    #expect(options.paperSize == .a4)
    #expect(options.orientation == .portrait)
    #expect(options.title.isEmpty)
    #expect(options.typedTitle == nil)
    #expect(options.pageSize == .a4)
    #expect(NewDocumentOptions.templatePatterns == [.blank, .dotted, .lined, .grid, .cornell, .music])
    #expect(NewDocumentPaperSize.allCases.map(\.title) == ["A4", "Letter", "A5", "Slide 16:9"])
}

@Test func paperColourIsChosenKeptAndRemembered() throws {
    var options = NewDocumentOptions()
    #expect(options.paper.colour == .white)
    options.paper.select(.dark)
    #expect(options.paper.lineColor == PaperColour.dark.line)
    options.select(.lined)
    #expect(options.paper.colour == .dark, "another template keeps the colour")
    let stored = try JSONDecoder().decode(NewDocumentOptions.self, from: JSONEncoder().encode(options))
    #expect(stored.paper.colour == .dark)
    options.paper.backgroundColor = ColorRGBA(r: 1, g: 2, b: 3)
    #expect(options.paper.colour == nil)
}

@Test func blackInkShowsLightOnDarkPaperOnly() {
    var dark = PaperStyle(pattern: .lined)
    dark.select(.dark)
    let page = PageInfo(size: .a4, paper: dark), here = CGPoint(x: 50, y: 50)
    #expect(page.hasDarkPaper)
    #expect(!page.shownInk(.black, at: here, over: []).vanishes(onDark: true))
    #expect(page.shownInk(ColorRGBA(r: 0, g: 0, b: 0, a: 90), at: here, over: []).a == 90)
    let red = ColorRGBA(r: 200, g: 30, b: 30)
    #expect(page.shownInk(red, at: here, over: []) == red)
    let note = CanvasElement.text(TextElement(frame: CGRect(x: 40, y: 40, width: 60, height: 60), text: "", fillColor: .highlighterYellow))
    #expect(page.shownInk(.black, at: here, over: [note]) == .black, "a sticky note is a paper of its own")
    #expect(page.shownInk(.black, at: CGPoint(x: 10, y: 10), over: [note]) != .black)
    #expect(PageInfo(size: .a4, paper: PaperStyle(pattern: .lined)).shownInk(.black, at: here, over: []) == .black)
}

@Test func sizeAndOrientationDecideThePage() {
    var options = NewDocumentOptions()
    options.select(size: .letter)
    #expect(options.pageSize == .letter)
    options.orientation = .landscape
    #expect(options.pageSize == PageSize(width: 792, height: 612))
    options.select(size: .a5)
    #expect(options.pageSize == PageSize(width: 595.28, height: 419.53))
    // Slide 16:9 is always landscape: 960 × 540.
    options.select(size: .slide)
    #expect(options.orientation == .landscape)
    #expect(options.orientationChoice == nil)
    #expect(options.pageSize == PageSize(width: 960, height: 540))
    // Leaving Slide keeps landscape.
    options.select(size: .a4)
    #expect(options.orientationChoice == .landscape)
    #expect(options.pageSize == PageSize(width: 841.89, height: 595.28))
    options.orientation = .portrait
    #expect(options.pageSize == .a4)
}

@Test func titleIsTrimmedCappedAndValidated() {
    var options = NewDocumentOptions()
    options.title = "  Analysis — Übung 3  "
    #expect(options.typedTitle == "Analysis — Übung 3")
    #expect(options.titleProblem == nil)
    options.title = "   \n "
    #expect(options.typedTitle == nil)
    #expect(options.titleProblem == nil)
    options.title = String(repeating: "a", count: NewDocumentOptions.titleLimit)
    #expect(options.titleProblem == nil)
    options.title += "b"
    #expect(options.titleProblem == "Use 120 characters or fewer.")
    #expect(!options.canCreate)
    #expect(options.typedTitle?.count == NewDocumentOptions.titleLimit)
}

@Test func optionsRoundTripWithoutTheTitle() {
    let options = NewDocumentOptions(paperSize: .letter, orientation: .landscape, title: "Board plan")
    let decoded = try! JSONDecoder().decode(NewDocumentOptions.self, from: JSONEncoder().encode(options))
    #expect(decoded.paperSize == .letter && decoded.orientation == .landscape)
    #expect(decoded.title.isEmpty, "the title is never remembered")
}

@Test func decodingToleratesMissingAndUnknownValues() throws {
    let json = #"{"paperSize":"a3","orientation":"diagonal"}"#
    let options = try JSONDecoder().decode(NewDocumentOptions.self, from: Data(json.utf8))
    #expect(options.paperSize == .a4)
    #expect(options.orientation == .portrait)
    #expect(options.paper == PaperStyle(pattern: .dotted))
    let empty = try JSONDecoder().decode(NewDocumentOptions.self, from: Data("{}".utf8))
    #expect(empty == .defaults)
}

@Test func templateNamingAndChoosing() {
    #expect(NewDocumentOptions.name(of: .grid) == "Squared")
    #expect(NewDocumentOptions.name(of: .blank) == "Blank")
    #expect(NewDocumentOptions.name(of: .cornell) == "Cornell")
    #expect(NewDocumentOptions.name(of: .music) == "Music")
    var options = NewDocumentOptions(paper: PaperStyle(pattern: .dotted, lineColor: .init(r: 255, g: 0, b: 0), backgroundColor: .init(r: 255, g: 249, b: 225)))
    options.select(.grid)
    #expect(options.paper.pattern == .grid)
    #expect(options.paper.spacing == 24)
    #expect(options.paper.backgroundColor == .init(r: 255, g: 249, b: 225), "the paper colour stays")
    #expect(options.paper.lineColor == .init(r: 255, g: 0, b: 0), "the line colour stays")
    // Checklist is a real template, not one N6 offers.
    options.select(.checklist)
    #expect(options.paper.pattern == .checklist)
}

/// A memory that has nothing yet, in settings of its own. Call `forget` at the end.
private func emptyMemory() -> (memory: NewDocumentMemory, defaults: UserDefaults, forget: () -> Void) {
    let suite = "MarginNewDocumentTests-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    return (NewDocumentMemory(defaults: defaults), defaults, { defaults.removePersistentDomain(forName: suite) })
}

@Test func memoryRoundTripsAndForgetsTheTitle() {
    let (memory, defaults, forget) = emptyMemory()
    defer { forget() }
    #expect(memory.load() == .defaults)
    var options = NewDocumentOptions()
    options.select(.cornell)
    options.select(size: .slide)
    options.title = "Secret title"
    memory.save(options)
    let loaded = memory.load()
    #expect(loaded.paper.pattern == .cornell)
    #expect(loaded.paperSize == .slide)
    #expect(loaded.orientation == .landscape)
    #expect(loaded.title.isEmpty)
    // Garbage in the store falls back to the defaults.
    defaults.set(Data("not json".utf8), forKey: NewDocumentMemory.defaultKey)
    #expect(memory.load() == .defaults)
}

@MainActor @Test func createMakesTheNotebookWithTheChosenSettings() throws {
    let library = try freshStore()
    let folder = try library.createFolder(name: "Mathematik")
    let (memory, _, forget) = emptyMemory()
    defer { forget() }
    var options = NewDocumentOptions()
    options.select(.grid)
    options.select(size: .letter)
    options.orientation = .landscape
    options.title = "  Analysis — Übung 3 "
    let summary = try NewDocumentCreator.create(options, folderID: folder.id, in: library, memory: memory)
    #expect(summary.title == "Analysis — Übung 3")
    #expect(summary.folderIDs == [folder.id])
    let doc = try library.openNotebook(summary.id)
    #expect(doc.notebook.pages.count == 1)
    #expect(doc.notebook.defaultPageSize == PageSize(width: 792, height: 612))
    #expect(doc.notebook.pages[0].size == PageSize(width: 792, height: 612))
    #expect(doc.notebook.defaultPaper.pattern == .grid)
    #expect(doc.notebook.pages[0].paper.pattern == .grid)
    #expect(memory.load().paperSize == .letter && memory.load().orientation == .landscape)
    #expect(memory.load().title.isEmpty)
    // Blank title → the dated name; a folder that has gone falls back to the top level.
    let untitled = try NewDocumentCreator.create(NewDocumentOptions(), folderID: UUID(), in: library)
    #expect(untitled.title.hasPrefix("Notebook · "))
    #expect(untitled.folderIDs.isEmpty)
    #expect(library.notebooks.count == 2)
}

@MainActor @Test func quickCreateUsesTheRememberedSettings() throws {
    let library = try freshStore()
    let (memory, _, forget) = emptyMemory()
    defer { forget() }
    let first = try NewDocumentCreator.quickCreate(folderID: nil, in: library, memory: memory)
    let firstDoc = try library.openNotebook(first.id)
    #expect(first.title.hasPrefix("Notebook · "))
    #expect(firstDoc.notebook.pages[0].paper.pattern == .dotted)
    #expect(firstDoc.notebook.pages[0].size == .a4)
    // After a full-path creation in a folder, the next quick create uses those settings and that folder.
    let folder = try library.createFolder(name: "Personal")
    var chosen = NewDocumentOptions()
    chosen.select(.music)
    chosen.select(size: .a5)
    try NewDocumentCreator.create(chosen, folderID: folder.id, in: library, memory: memory)
    let next = try NewDocumentCreator.quickCreate(folderID: folder.id, in: library, memory: memory)
    let doc = try library.openNotebook(next.id)
    #expect(doc.notebook.pages[0].paper.pattern == .music)
    #expect(doc.notebook.pages[0].size == PageSize(width: 419.53, height: 595.28))
    #expect(next.folderIDs == [folder.id])
    // A quick note is named by the app; the name is not remembered for the next one.
    let note = try NewDocumentCreator.quickCreate(title: "Quick Note", folderID: nil, in: library, memory: memory)
    #expect(note.title == "Quick Note")
    #expect(try library.openNotebook(note.id).notebook.pages[0].paper.pattern == .music)
    #expect(try NewDocumentCreator.quickCreate(folderID: nil, in: library, memory: memory).title == first.title + " (2)")
}

@MainActor @Test func aNotebookWithoutANameIsCalledAfterItsFolderAndTheDay() throws {
    let library = try freshStore()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let day = Date(timeIntervalSince1970: 1_798_416_000)   // 28 December 2026
    func title(_ folder: UUID?) -> String {
        NewDocumentCreator.defaultTitle(folderID: folder, in: library, now: day, calendar: calendar, locale: Locale(identifier: "en_US"))
    }
    let biology = try library.createFolder(name: "Biology")
    #expect(title(nil) == "Notebook · Dec 28")
    #expect(title(biology.id) == "Biology · Dec 28")
    #expect(title(UUID()) == "Notebook · Dec 28")   // a folder that has gone
    for next in ["Biology · Dec 28 (2)", "Biology · Dec 28 (3)"] {
        try library.createNotebook(title: title(biology.id), coverColor: .black)
        #expect(title(biology.id) == next)
    }
}

@MainActor @Test func locationRowsListHomeThenTheFolderTree() throws {
    let library = try freshStore()
    let university = try library.createFolder(name: "University")
    let semester = try library.createFolder(name: "Semester 1", parent: university.id)
    let maths = try library.createFolder(name: "Mathematik", parent: semester.id)
    _ = try library.createFolder(name: "Personal")
    let rows = NewDocumentLocations.rows(folders: library.folders)
    #expect(rows.map(\.name) == ["Home", "Personal", "University", "Semester 1", "Mathematik"])
    #expect(rows.map(\.depth) == [0, 0, 0, 1, 2])
    #expect(rows[0].id == nil)
    #expect(rows.last?.id == maths.id)
    #expect(NewDocumentLocations.name(for: maths.id, folders: library.folders) == "Mathematik")
    #expect(NewDocumentLocations.name(for: nil, folders: library.folders) == "Home")
    #expect(NewDocumentLocations.name(for: UUID(), folders: library.folders) == "Home")
    // Orphans are listed at the top level. A cycle is never shown as its own parent: one folder of the cycle is
    // listed at the top level (the other follows it as a child) and the list stops, so it can never loop forever.
    let a = Folder(name: "A")
    let b = Folder(name: "B", parentID: a.id)
    let withoutA = Folder(id: a.id, name: "A", parentID: b.id)
    let orphan = Folder(name: "Orphan", parentID: UUID())
    let cyclic = NewDocumentLocations.rows(folders: [withoutA, b, orphan])
    #expect(cyclic.map(\.name) == ["Home", "Orphan", "A", "B"])
    #expect(cyclic.map(\.depth) == [0, 0, 0, 1])
    #expect(cyclic.count == 4)
}

@Test func newDocumentCommandsAreInTheNewMenu() {
    #expect(CommandMenus.new.flatMap { $0 }.contains(.newDocument))
    #expect(CommandMenus.new.flatMap { $0 }.contains(.newNotebook))
    #expect(!CommandMenus.new.flatMap { $0 }.contains(.quickNote), "two choices: at once, or with options")
    #expect(CommandCatalog.standard[.quickNote] != nil, "it stays in the menu bar")
    #expect(CommandMenus.new.first?.first == .newNotebook, "the one-tap Notebook stays the first item")
}
