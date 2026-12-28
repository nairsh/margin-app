import Foundation
import Testing
@testable import MarginCore

// T1 Tag editor (Figma 137:65577): the editor's rules (`TagEditorLogic`), the palette, and the store actions the
// editor's sheet calls (create with merge, rename with merge, recolour, delete with tombstone, tags on a document).

@Test func paletteHasTheNineFigmaColoursAndTheDefaultIsBlue() {
    #expect(TagPalette.colors.count == 9)
    #expect(TagPalette.names == ["Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink", "Gray"])
    #expect(TagPalette.names.count == TagPalette.colors.count)
    #expect(TagPalette.defaultColor == ColorRGBA(r: 0x2F, g: 0x6F, b: 0xEB))
    // Exact palette colours stay as they are; no colour is blue; a pre-sheet colour shows as the nearest swatch.
    for color in TagPalette.colors {
        #expect(TagPalette.color(for: Tag(name: "x", color: color)) == color)
    }
    #expect(TagPalette.color(for: Tag(name: "x")) == TagPalette.defaultColor)
    #expect(TagPalette.color(for: Tag(name: "x", color: .inkBlue)) == ColorRGBA(r: 0x2F, g: 0x6F, b: 0xEB))
    #expect(TagPalette.color(for: Tag(name: "x", color: ColorRGBA(r: 0x60, g: 0x62, b: 0x66))) == TagPalette.colors[8], "near-grey reads grey")
    #expect(TagPalette.color(for: Tag(name: "x", color: ColorRGBA(r: 0x30, g: 0xA0, b: 0x50))) == TagPalette.colors[3])
}

@Test func namesAreTrimmedAndComparedIgnoringCaseAccentsAndSpaces() {
    let tags = [Tag(name: "Étude"), Tag(name: "Exam"), Tag(name: "  exam "), Tag(name: "Math", color: nil)]
    #expect(TagEditorLogic.trim("  Bio \n") == "Bio")
    #expect(TagEditorLogic.ordered([Tag(name: "math"), Tag(name: "Biology"), Tag(name: "Exam")]).map(\.name) == ["Biology", "Exam", "math"])
    #expect(TagEditorLogic.existing(named: "ETUDE", in: tags)?.name == "Étude")
    #expect(TagEditorLogic.existing(named: " étude ", in: tags)?.name == "Étude")
    #expect(TagEditorLogic.existing(named: "EXAM", in: tags)?.id == tags[1].id)
    #expect(TagEditorLogic.existing(named: "EXAM", in: tags, excluding: tags[1].id)?.name == "  exam ")
    #expect(TagEditorLogic.existing(named: "Nope", in: tags) == nil)
}

@Test func savingANameDecidesCreateRenameMergeOrNoChange() {
    let course = Tag(name: "Course", color: TagPalette.colors[3])
    let tags = [course, Tag(name: "Math")]

    #expect(TagEditorLogic.outcome(for: "  ", editing: nil, in: tags) == .invalid)
    #expect(TagEditorLogic.outcome(for: "  ", editing: course.id, in: tags) == .invalid)
    #expect(TagEditorLogic.outcome(for: "Course", editing: course.id, in: tags) == .unchanged)
    #expect(TagEditorLogic.outcome(for: " Course ", editing: course.id, in: tags) == .unchanged, "trimming alone is no rename")
    #expect(TagEditorLogic.outcome(for: "  course ", editing: nil, in: tags) == .merge(into: course), "case-insensitive match")
    #expect(TagEditorLogic.outcome(for: "MATH", editing: course.id, in: tags) == .merge(into: tags[1]))
    #expect(TagEditorLogic.outcome(for: "Maths", editing: course.id, in: tags) == .rename(to: "Maths"))
    #expect(TagEditorLogic.outcome(for: "  Physics ", editing: nil, in: tags) == .create(name: "Physics"))
    #expect(TagEditorLogic.existing(named: "math", in: tags, excluding: course.id)?.id == tags[1].id)
    #expect(TagEditorLogic.existing(named: "Course", in: tags, excluding: course.id) == nil)
}

@Test func newTagsGetAColourOfTheirOwn() {
    #expect(TagPalette.next(after: []) == TagPalette.defaultColor)
    var tags: [MarginCore.Tag] = []
    for _ in TagPalette.colors { tags.append(MarginCore.Tag(name: "t", color: TagPalette.next(after: tags))) }
    #expect(Set(tags.map(\.color)).count == TagPalette.colors.count)
    #expect(TagPalette.next(after: tags) == TagPalette.defaultColor, "all taken")
    tags[0].deletedAt = .now
    tags[3].deletedAt = .now
    #expect(TagPalette.next(after: tags) == TagPalette.defaultColor, "a deleted tag's colour is free")
}

@Test func rowsListEveryLiveTagByNameWithItsCount() {
    let a = Tag(name: "Exam"), b = Tag(name: "Lecture"), c = Tag(name: "To review")
    var dead = Tag(name: "Old")
    dead.deletedAt = .now
    let library = TagEditorLogic.rows(tags: [c, b, a, dead], counts: [a.id: 2])
    #expect(library.map(\.tag.name) == ["Exam", "Lecture", "To review"])
    #expect(library.map(\.count) == [2, 0, 0])
}

@Test func selectionFallsBackToTheFirstRemainingTag() {
    let a = Tag(name: "A"), b = Tag(name: "B")
    #expect(TagEditorLogic.selection(after: b.id, in: [a, b]) == b.id)
    #expect(TagEditorLogic.selection(after: UUID(), in: [a, b]) == a.id, "the selected tag was deleted or merged away")
    #expect(TagEditorLogic.selection(after: b.id, in: []) == nil, "nothing left: New tag")
    #expect(TagEditorLogic.selection(after: nil, in: [a]) == a.id)
}

@Test func deleteCopyNamesTheTagAndTheDocumentCount() {
    #expect(TagEditorLogic.documentCountText(1) == "1 document")
    #expect(TagEditorLogic.documentCountText(3) == "3 documents")
    let three = TagEditorLogic.deleteMessage(tag: "Exam", documentCount: 3)
    #expect(three.contains("“Exam” is on 3 documents and their pages."))
    #expect(three.contains("can't be undone"))
    let none = TagEditorLogic.deleteMessage(tag: "Exam", documentCount: 0)
    #expect(none.hasPrefix("No documents have “Exam”."))
    #expect(TagEditorLogic.deleteMessage(tag: "Exam", documentCount: 1).contains("is on 1 document and their pages."))
}

// MARK: Store actions

@Test @MainActor func createReturnsTheExistingTagWhenTheNameIsTakenIgnoringCase() throws {
    let s = try freshStore()
    let first = try s.createOrFindTag(name: "  Lecture ", color: TagPalette.colors[5])
    #expect(!first.merged && first.name == "Lecture" && first.tag.color == TagPalette.colors[5])
    let again = try s.createOrFindTag(name: "LECTURE", color: TagPalette.colors[0])
    #expect(again.merged && again.tag.id == first.tag.id && again.tag.color == TagPalette.colors[5], "the old tag and its colour win")
    #expect(s.tags.count == 1)
    let plain = try s.createOrFindTag(name: "Exam")
    #expect(plain.tag.color == TagPalette.defaultColor, "no colour chosen = the default blue")
    // A deleted tag's name can be used again under a new id.
    try s.deleteTag(first.tag.id)
    let reused = try s.createOrFindTag(name: "Lecture")
    #expect(!reused.merged && reused.tag.id != first.tag.id)
}

@Test @MainActor func renamingMergesIntoAnExistingTagAndKeepsItsColour() throws {
    let s = try freshStore()
    let math = try s.createTag(name: "Math", color: TagPalette.colors[4])
    let maths = try s.createTag(name: "Maths", color: TagPalette.colors[0])
    let a = try s.createNotebook(title: "A", coverColor: .black).id
    let b = try s.createNotebook(title: "B", coverColor: .black).id
    try s.setTags(a, [math.id])
    try s.setTags(b, [math.id, maths.id])
    let docB = try s.openNotebook(b)
    let page = docB.notebook.pages[0].id
    try docB.setTags([math.id], forPage: page)
    try docB.save()

    // Renaming to its own name (ignoring case and spaces) changes nothing; an empty name is refused.
    let same = try s.renameOrMergeTag(maths.id, to: " maths ")
    #expect(same.id == maths.id && same.name == "Maths" && same.color == TagPalette.colors[0])
    #expect(s.tags.map(\.name) == ["Math", "Maths"])
    #expect(throws: StorageError.self) { try s.renameOrMergeTag(maths.id, to: "   ") }

    // Rename in place: same id, so the tag stays on every document.
    let renamed = try s.renameOrMergeTag(math.id, to: "  Mathematics ")
    #expect(renamed.id == math.id && renamed.name == "Mathematics" && renamed.color == TagPalette.colors[4])
    #expect(s.notebooks.first { $0.id == a }?.tagIDs == [math.id])

    // Merging "Mathematics" into "Maths": that tag wins; "Mathematics" is tombstoned, and every document and page
    // that had it now has "Maths" instead (nothing is untagged by a merge).
    try s.createSmartFolder(name: "Numbers", query: LibraryQuery(rules: [.tagsAny([math.id]), .tagsAll([math.id])]))
    let merged = try s.renameOrMergeTag(math.id, to: "MATHS")
    #expect(merged.id == maths.id && merged.name == "Maths" && merged.color == TagPalette.colors[0])
    #expect(s.tags.map(\.id) == [maths.id])
    #expect(s.allTags.first { $0.id == math.id }?.deletedAt != nil, "the merged-away tag keeps a tombstone for sync")
    #expect(s.notebooks.first { $0.id == a }?.tagIDs == [maths.id], "a document with the merged tag moves to the winner")
    #expect(s.notebooks.first { $0.id == b }?.tagIDs == [maths.id])
    let reopened = try s.openNotebook(b)
    #expect(reopened.notebook.pages[0].tagIDs == [maths.id], "a page tagged with the merged tag gets the winner")

    // Everything above is on disk: a reload shows the same library.
    let reloaded = try freshStore(s.rootURL)
    #expect(reloaded.tags.map(\.id) == [maths.id])
    #expect(reloaded.smartFolders.first?.query.rules == [.tagsAny([maths.id]), .tagsAll([maths.id])])
    let late = try reloaded.openNotebook(a)
    try late.setTags([math.id], forPage: late.notebook.pages[0].id)
    try late.save()
    try reloaded.applyTagAliases()
    let repaired = try reloaded.openNotebook(a)
    #expect(repaired.notebook.pages[0].tagIDs == [maths.id])
    #expect(reloaded.allTags.first { $0.id == math.id }?.deletedAt != nil)
}

@Test @MainActor func recolouringSetsTheColourAndSyncsIt() throws {
    let s = try freshStore()
    let tag = try s.createTag(name: "Exam", color: TagPalette.colors[0])
    let legacy = try s.createTag(name: "Old", color: .inkBlue)
    try s.setTagColor(tag.id, TagPalette.colors[6])
    #expect(s.tags.first { $0.id == tag.id }?.color == TagPalette.colors[6])
    #expect(s.tags.first { $0.id == legacy.id }?.color == .inkBlue, "opening a legacy tag changes nothing until a colour is picked")
    try s.setTagColor(legacy.id, TagPalette.colors[5])
    #expect(s.tags.first { $0.id == legacy.id }?.color == TagPalette.colors[5])
    #expect(try freshStore(s.rootURL).tags.first { $0.id == tag.id }?.color == TagPalette.colors[6])
}

@Test @MainActor func deleteTakesTheTagOffEveryDocumentAndPageAndLeavesATombstone() throws {
    let s = try freshStore()
    let exam = try s.createTag(name: "Exam", color: TagPalette.colors[0])
    let keep = try s.createTag(name: "Keep", color: TagPalette.colors[3])
    let a = try s.createNotebook(title: "A", coverColor: .black).id
    let b = try s.createNotebook(title: "B", coverColor: .black).id
    let c = try s.createNotebook(title: "C", coverColor: .black).id
    try s.setTags(a, [exam.id, keep.id])
    try s.setTags(b, [exam.id])
    let docA = try s.openNotebook(a)
    let page = docA.notebook.pages[0].id
    try docA.setTags([exam.id], forPage: page)
    try docA.save()
    #expect(s.documentCounts(of: [exam.id, keep.id]) == [exam.id: 2, keep.id: 1])
    // C has "Keep" on two pages but not on the notebook: still one document.
    let docC = try s.openNotebook(c)
    try docC.setTags([keep.id], forPage: docC.notebook.pages[0].id)
    try docC.setTags([keep.id], forPage: try docC.addPage().id)
    try docC.save()
    #expect(s.documentCounts(of: [exam.id, keep.id]) == [exam.id: 2, keep.id: 2])

    try s.deleteTag(exam.id)
    #expect(s.tags.map(\.id) == [keep.id])
    #expect(s.allTags.first { $0.id == exam.id }?.deletedAt != nil, "tombstone, so the delete syncs")
    #expect(s.notebooks.first { $0.id == a }?.tagIDs == [keep.id])
    #expect(s.notebooks.first { $0.id == b }?.tagIDs == [])
    #expect(s.notebooks.first { $0.id == c }?.tagIDs == [])
    #expect(s.documentCounts(of: [exam.id]) == [:])
    #expect(try s.openNotebook(a).notebook.pages[0].tagIDs == [], "pages lose it too")
    #expect(try freshStore(s.rootURL).tags.map(\.id) == [keep.id])
}

@Test @MainActor func aTagGoesOnAndOffDocumentsButStaysOnTheirPages() throws {
    let s = try freshStore()
    let a = try s.createNotebook(title: "A", coverColor: .black).id
    let b = try s.createNotebook(title: "B", coverColor: .black).id
    let exam = try s.createTag(name: "Exam", color: TagPalette.colors[8])
    let lecture = try s.createTag(name: "Lecture", color: TagPalette.colors[5])
    try s.setTags(b, [lecture.id])
    let docA = try s.openNotebook(a)
    try docA.setTags([exam.id], forPage: docA.notebook.pages[0].id)
    try docA.save()

    // Already on B: only A is written.
    let file = Layout.notebookFile(Layout.package(s.rootURL, b))
    let before = try Data(contentsOf: file)
    try s.setTag(lecture.id, on: true, for: [a, b])
    #expect(s.documentCounts(of: [lecture.id]) == [lecture.id: 2])
    #expect(try Data(contentsOf: file) == before)

    // Ticked by mistake and unticked again: the page keeps the tag it had.
    try s.setTag(exam.id, on: true, for: [a, b])
    try s.setTag(exam.id, on: false, for: [a, b])
    #expect(s.summary(a)?.tagIDs == [lecture.id] && s.summary(b)?.tagIDs == [lecture.id])
    #expect(try s.openNotebook(a).notebook.pages[0].tagIDs == [exam.id])
    let saved = try freshStore(s.rootURL)
    #expect(saved.summary(a)?.tagIDs == [lecture.id], "saved")
    #expect(try saved.openNotebook(a).notebook.pages[0].tagIDs == [exam.id])

    try s.setTag(exam.id, on: true, for: [UUID()])   // a document that is gone is a no-op
}
