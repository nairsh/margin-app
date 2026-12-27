import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MarginCore

// V3.5 export sheet (N13, M10): page ranges, file names, scope → pages, page template, PNG export.

@Test func pageRangeParsesListsRangesAndDashes() throws {
    #expect(try ExportPageRange.parse("1-3, 7", pageCount: 10) == [0, 1, 2, 6])
    #expect(try ExportPageRange.parse(" 7 ,1 - 3 ", pageCount: 10) == [0, 1, 2, 6])
    #expect(try ExportPageRange.parse("5–3; 4 9", pageCount: 10) == [2, 3, 4, 8])
    #expect(try ExportPageRange.parse("2,2,1-2", pageCount: 2) == [0, 1])
    #expect(try ExportPageRange.parse("3—3", pageCount: 3) == [2])
}

@Test func pageRangeRejectsBadInputWithAReason() throws {
    #expect(throws: ExportOptionError.emptyRange) { try ExportPageRange.parse("  , ", pageCount: 3) }
    #expect(throws: ExportOptionError.invalidRangePart("a")) { try ExportPageRange.parse("1, a", pageCount: 3) }
    #expect(throws: ExportOptionError.invalidRangePart("1-2-3")) { try ExportPageRange.parse("1-2-3", pageCount: 3) }
    #expect(throws: ExportOptionError.invalidRangePart("-2")) { try ExportPageRange.parse("-2", pageCount: 3) }
    #expect(throws: ExportOptionError.pageOutOfRange(4, pageCount: 3)) { try ExportPageRange.parse("2-4", pageCount: 3) }
    #expect(throws: ExportOptionError.pageOutOfRange(0, pageCount: 3)) { try ExportPageRange.parse("0", pageCount: 3) }
    // PR #43: a dash never joins across a comma or semicolon ("1,-5" used to export pages 1-5).
    #expect(throws: ExportOptionError.invalidRangePart("-5")) { try ExportPageRange.parse("1,-5", pageCount: 9) }
    #expect(throws: ExportOptionError.invalidRangePart("3-")) { try ExportPageRange.parse("3-", pageCount: 9) }
    #expect(throws: ExportOptionError.invalidRangePart("-")) { try ExportPageRange.parse("-", pageCount: 9) }
    #expect(throws: ExportOptionError.invalidRangePart("-2")) { try ExportPageRange.parse("1;;-2", pageCount: 9) }
    #expect(throws: ExportOptionError.invalidRangePart("3-")) { try ExportPageRange.parse("3-, 5", pageCount: 9) }
    #expect(try ExportPageRange.parse("1 -5, 7", pageCount: 9) == [0, 1, 2, 3, 4, 6])
    #expect(ExportOptionError.pageOutOfRange(4, pageCount: 1).message == "Page 4 doesn't exist. This notebook has 1 page.")
}

@Test func scopeMapsToPageIDsInNotebookOrder() throws {
    let p = (0..<4).map { _ in UUID() }
    #expect(try ExportPageRange.pageIDs(for: .all, pages: p, current: p[1], selected: nil) == nil)
    #expect(try ExportPageRange.pageIDs(for: .current, pages: p, current: p[2], selected: nil) == [p[2]])
    #expect(try ExportPageRange.pageIDs(for: .selected, pages: p, current: nil, selected: [p[3], p[0], UUID()]) == [p[0], p[3]])
    #expect(try ExportPageRange.pageIDs(for: .range("4, 2"), pages: p, current: nil, selected: nil) == [p[1], p[3]])
    #expect(throws: ExportOptionError.noCurrentPage) { try ExportPageRange.pageIDs(for: .current, pages: p, current: UUID(), selected: nil) }
    #expect(throws: ExportOptionError.nothingSelected) { try ExportPageRange.pageIDs(for: .selected, pages: p, current: nil, selected: []) }
}

@Test func fileNamesAreSafeAndCarryTheFormatsExtension() {
    #expect(ExportFileName.suggested(title: "Math Notes", kind: .pdf, pageCount: 3) == "Math Notes.pdf")
    #expect(ExportFileName.suggested(title: "Math Notes", kind: .image, pageCount: 1) == "Math Notes.png")
    #expect(ExportFileName.suggested(title: "Math Notes", kind: .image, pageCount: 3) == "Math Notes")
    #expect(ExportFileName.suggested(title: "a/b:c", kind: .bundle, pageCount: 3) == "a-b-c.marginexport")
    #expect(ExportFileName.resolve("Math Notes.pdf", title: "x", kind: .image, pageCount: 1) == "Math Notes.png")
    #expect(ExportFileName.resolve("Week 3.v2", title: "x", kind: .pdf, pageCount: 1) == "Week 3.v2.pdf")
    #expect(ExportFileName.resolve("  ", title: "Physics", kind: .pdf, pageCount: 1) == "Physics.pdf")
    #expect(ExportFileName.resolve(".hidden", title: "x", kind: .pdf, pageCount: 1) == "-hidden.pdf")
    #expect(ExportFileName.resolve("../../etc", title: "x", kind: .pdf, pageCount: 1) == "-.-..-etc.pdf")
    #expect(ExportFileName.resolve("", title: "", kind: .pdf, pageCount: 1) == "Notebook.pdf")
    #expect(ExportFileName.resolve(String(repeating: "a", count: 300), title: "x", kind: .pdf, pageCount: 1).count == 124)
    #expect(!ExportKind.bundle.offersPaperOption && ExportKind.image.offersPaperOption)
}

@Test @MainActor func leavingOutThePageTemplateKeepsPaperColourAndPages() throws {
    let store = try freshStore(), doc = try store.inkedNotebook(pages: 2)
    try doc.setPaper(.lined, forPages: [doc.notebook.pages[0].id])
    try doc.save()
    let source = try store.exportSource(doc.notebook.id)
    #expect(source.notebook.pages.contains { $0.paper.pattern != .blank })
    let plain = source.withoutPaperTemplate()
    #expect(plain.notebook.pages.map(\.id) == source.notebook.pages.map(\.id))
    #expect(plain.notebook.pages.allSatisfy { $0.paper.pattern == .blank })
    #expect(zip(plain.notebook.pages, source.notebook.pages).allSatisfy { $0.paper.backgroundColor == $1.paper.backgroundColor })
    #expect(plain.notebook.modifiedAt == source.notebook.modifiedAt)
}

@Test @MainActor func imageExportWritesOnePNGOrAFolderOfNumberedPNGs() async throws {
    let store = try freshStore(), doc = try store.inkedNotebook(pages: 3)
    let source = try store.exportSource(doc.notebook.id)
    let dir = store.rootURL.appending(path: "out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let calls = ProgressLog()
    let folder = try await NotebookExporter.exportImages(source, named: "Notes", into: dir, maxPixelSize: 300) { d, t in calls.append(d, t) }
    #expect(folder.lastPathComponent == "Notes")
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    #expect(files == ["Page 01.png", "Page 02.png", "Page 03.png"])
    let image = try #require(CGImageSourceCreateWithURL(folder.appending(path: "Page 01.png") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    #expect(max(image.width, image.height) == 300)
    #expect(calls.values.last == [3, 3])

    let one = try await NotebookExporter.exportImages(source.restricted(to: [doc.notebook.pages[1].id]), named: "One", into: dir, maxPixelSize: 100)
    #expect(one.lastPathComponent == "One.png" && FileManager.default.fileExists(atPath: one.path))
    // Nothing but the two results: no temp leftovers.
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["Notes", "One.png"])
}

@Test @MainActor func cancelledImageExportLeavesNothing() async throws {
    let store = try freshStore(), doc = try store.inkedNotebook(pages: 3)
    let source = try store.exportSource(doc.notebook.id)
    let dir = store.rootURL.appending(path: "cancel", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let task = Task.detached {
        try await NotebookExporter.exportImages(source, named: "Notes", into: dir, maxPixelSize: 100) { done, _ in
            if done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
}
