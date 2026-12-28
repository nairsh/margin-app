import Foundation
import Testing
@testable import MarginCore

private let gmt: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()
private let noon = Date(timeIntervalSince1970: 1_798_459_200)   // 28 December 2026, 12:00
private func daysAgo(_ days: Double) -> Date { noon.addingTimeInterval(-days * 86_400) }

@Test func datesFallIntoTheirGroup() {
    func group(_ days: Double) -> DateGroup { DateGroup(daysAgo(days), now: noon, calendar: gmt) }
    #expect(group(0) == .today && group(0.49) == .today && group(-1) == .today)   // a clock that runs ahead
    #expect(group(0.51) == .yesterday && group(1.49) == .yesterday)
    #expect(group(1.51) == .lastWeek && group(6) == .lastWeek)
    #expect(group(7) == .earlier && group(400) == .earlier)
}

@Test func manyDocumentsAreCutIntoDateSections() throws {
    let ages: [Double] = [0, 0, 1, 2, 3, 5, 9, 20, 40]
    func sections(_ ages: [Double]) -> [DateSection<Double>]? { DateGroup.sections(ages, date: daysAgo, now: noon, calendar: gmt) }
    let newest = try #require(sections(ages))
    #expect(newest.map(\.group) == [.today, .yesterday, .lastWeek, .earlier])
    #expect(newest.flatMap(\.items) == ages)   // nothing lost, same order
    #expect(sections(ages.reversed())?.map(\.group) == [.earlier, .lastWeek, .yesterday, .today])
    #expect(sections(Array(ages.dropLast())) == nil, "a small library has no headings")
    #expect(sections(Array(repeating: 0, count: 30)) == nil, "one group needs no heading")
}

/// UX-087: "Date Modified" is about the pages.
@MainActor @Test func renamingKeepsTheDateModified() throws {
    let library = try freshStore()
    let notebook = try library.createNotebook(title: "Old", coverColor: .black)
    try library.renameNotebook(notebook.id, to: "New")
    #expect(library.summary(notebook.id)?.title == "New")
    #expect(library.summary(notebook.id)?.modifiedAt == notebook.modifiedAt)
}

/// UX-036: the message says where a restored document went.
@Test func restoringSaysWhere() {
    let one = TrashRetention.restoredNotice(titles: ["Lecture"], folders: ["Biology"])
    #expect(one.contains("Lecture") && one.contains("Biology"))
    let two = TrashRetention.restoredNotice(titles: ["Lecture", "Lab"], folders: ["Biology"])
    #expect(two.contains("2") && two.contains("Biology"))
}

@MainActor @Test func deletingForeverSkipsWhatWasRestored() throws {
    let library = try freshStore()
    let ids = try ["Gone", "Restored", "Live"].map { try library.createNotebook(title: $0, coverColor: .black).id }
    try library.trashNotebooks(Set(ids.prefix(2)))
    try library.restoreNotebook(ids[1])
    try library.purgeTrashed(Set(ids))
    #expect(library.trashedNotebooks.isEmpty)
    #expect(Set(library.notebooks.map(\.title)) == ["Restored", "Live"])
    #expect(Set(try freshStore(library.rootURL).notebooks.map(\.title)) == ["Restored", "Live"])
}
