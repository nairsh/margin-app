import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: Templates

private func subpaths(_ pattern: PaperStyle.Pattern, size: CGSize = CGSize(width: 595.28, height: 841.89), rect: CGRect? = nil, spacing: Double = 24) -> Int {
    var n = 0
    PageRenderer.patternPath(PaperStyle(pattern: pattern, spacing: spacing), pageSize: size, rect: rect ?? CGRect(origin: .zero, size: size)).applyWithBlock {
        if $0.pointee.type == .moveToPoint { n += 1 }
    }
    return n
}

@Test func templatePatternsDrawTheirParts() {
    // A4, 24pt rows. Cornell: the 33 lined rules + cue column + summary line.
    #expect(subpaths(.cornell) == 35)
    // Checklist: 33 rules + a box in each of the 32 rows below the header.
    #expect(subpaths(.checklist) == 65)
    // Music: staves every 72pt from 72 while a whole staff fits (72...792 = 11), five lines each.
    #expect(subpaths(.music) == 55)
    // Tiles: a staff split across a tile edge draws all five lines between the two tiles (72...104 at y = 100).
    let w = 595.28
    #expect(subpaths(.music, rect: CGRect(x: 0, y: 0, width: w, height: 100)) == 4)
    #expect(subpaths(.music, rect: CGRect(x: 0, y: 100, width: w, height: 100)) == 6)   // 104, then 144...176
    // A tile left of the cue column has no cue line; a tile above the summary band no summary line.
    #expect(subpaths(.cornell, rect: CGRect(x: 0, y: 100, width: 100, height: 50)) == 2)
    // Silly spacing draws nothing.
    #expect(subpaths(.music, spacing: 0) == 0 && subpaths(.checklist, spacing: .nan) == 0)
}

/// Same guard as `paperPatternIsBoundedOnHugePages`: a hostile page size can't make a template allocate without bound.
@Test func templatePatternsAreBoundedOnHugePages() {
    let size = CGSize(width: 10_000_000, height: 10_000_000)
    #expect(subpaths(.cornell, size: size, spacing: 2) <= 10_002)
    #expect(subpaths(.checklist, size: size, spacing: 2) <= 20_000)
    #expect(subpaths(.music, size: size, spacing: 2) <= 50_000)
}

@Test @MainActor func templatesApplyToNewAndSelectedPages() throws {
    #expect(PaperStyle.catalog.map(\.pattern) == PaperStyle.Pattern.allCases && PaperStyle.catalog.count == 7)
    let store = try freshStore(), root = store.rootURL
    let doc = try store.openNotebook(try store.createNotebook(title: "T", paper: .lined, coverColor: .black).id)
    let p0 = doc.notebook.pages[0].id
    let inserted = try doc.addPage(paper: PaperStyle(pattern: .cornell), size: .letter)
    let p1 = inserted.id
    #expect(inserted.size == .letter && doc.notebook.defaultPageSize == .a4)
    let p2 = try doc.addPage().id
    func paper(_ id: UUID) -> PaperStyle.Pattern? { doc.notebook.pages.first { $0.id == id }?.paper.pattern }
    #expect(paper(p1) == .cornell && paper(p2) == .lined)

    let music = PaperStyle(pattern: .music)
    try doc.setPaper(music, forPages: [p0, p2, p2])
    #expect([p0, p1, p2].map(paper) == [.music, .cornell, .music])
    try doc.undo()                                        // one step for the whole selection
    #expect([p0, p1, p2].map(paper) == [.lined, .cornell, .lined])
    let unknown = UUID()
    #expect(throws: StorageError.pageNotFound(unknown)) { try doc.setPaper(music, forPages: [p0, unknown]) }
    #expect(paper(p0) == .lined)                          // nothing applied

    try doc.setPaper(PaperStyle(pattern: .checklist), forPages: [p2])
    try doc.save()
    let reopened = try freshStore(root).openNotebook(doc.notebook.id)
    #expect(reopened.notebook.pages.map(\.paper.pattern) == [.lined, .cornell, .checklist])
    #expect(reopened.notebook.pages[1].size == .letter)
}

// MARK: Laser

@Test func laserTrailFadesOut() {
    let times: [Double] = [0.2, 0.35, 0.7, 1.0, 1.2, .nan]
    let samples = times.enumerated().map { i, t in LaserTrail.Sample(point: CGPoint(x: Double(i), y: 0), time: t) }
    let visible = LaserTrail.visible(samples, at: 1.0, fade: 0.7)
    #expect(visible.map { $0.point.x } == [1, 2, 3, 4])   // too old and NaN are gone; order kept
    let expected: [Double] = [1 - 0.65 / 0.7, 1 - 0.3 / 0.7, 1, 1]   // a sample from the future counts as fresh
    #expect(visible.count == expected.count && zip(visible.map { $0.alpha }, expected).allSatisfy { abs($0 - $1) < 1e-9 })
    #expect(LaserTrail.visible(samples, at: 1.0, fade: 0).isEmpty)
    #expect(LaserTrail.visible([], at: 0).isEmpty)
}
