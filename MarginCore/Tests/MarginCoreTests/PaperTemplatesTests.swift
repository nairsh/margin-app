import Foundation
import Testing
@testable import MarginCore

@Test @MainActor func aPDFPageBecomesATemplateThatPagesAndNotebooksCanUse() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "PaperTemplatesTests-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "Forms.pdf")
    try makePDF([Spec(), Spec(media: CGRect(x: 0, y: 0, width: 300, height: 600))]).write(to: source)
    let templates = PaperTemplates(rootURL: root)
    let form = try await templates.add(pdfAt: source, page: 1, name: "Form")
    let turned = try await templates.add(pdfAt: source, page: 1, rotation: 1, name: "Turned")
    #expect(form.size == PageSize(width: 300, height: 600) && turned.size == PageSize(width: 600, height: 300))

    // The page is an ordinary PDF page of the notebook; the template is recognised and repeated.
    let store = try freshStore(root)
    let doc = try store.openNotebook(store.createNotebook(title: "Notes", coverColor: .black).id)
    let first = try doc.insertPDFPages(try await doc.preparePDF(at: templates.url(for: form.id)), after: nil)
    #expect(first.count == 1 && first[0].size == form.size && first[0].pdfBacking?.assetID == form.id)
    let backing = try #require(templates.backing(like: first[0]))
    let next = try doc.addPage(size: first[0].size, backing: backing)
    #expect(next.pdfBacking == first[0].pdfBacking && doc.notebook.pages.count == 3)
    #expect(templates.backing(like: doc.notebook.pages[0]) == nil && templates.backing(like: nil) == nil)
    let whole = try await store.importPDF(at: templates.url(for: form.id), title: "From the form")
    #expect(whole.pageCount == 1)
    try doc.save()

    // Survives a relaunch; deleting a template changes no page.
    let again = PaperTemplates(rootURL: root)
    #expect(again.all.map(\.name) == ["Form", "Turned"])
    try again.rename(turned.id, to: "Wide")
    try again.remove(form.id)
    #expect(PaperTemplates(rootURL: root).all.map(\.name) == ["Wide"])
    #expect(try freshStore(root).openNotebook(doc.notebook.id).notebook.pages.last?.pdfBacking?.assetID == form.id)
    #expect(FileManager.default.fileExists(atPath: doc.assetURL(form.id).path))

    // A damaged list loses the names, not the templates. A bad file adds nothing.
    try Data("{".utf8).write(to: root.appending(path: "Templates/templates.json"))
    let recovered = PaperTemplates(rootURL: root)
    #expect(recovered.all.map(\.id) == [turned.id] && recovered.all[0].size == turned.size)
    let junk = root.appending(path: "Junk.pdf")
    try Data("no".utf8).write(to: junk)
    await #expect(throws: PDFError.unreadable) { try await recovered.add(pdfAt: junk, name: "Junk") }
    await #expect(throws: PDFError.pageNotFound(9)) { try await recovered.add(pdfAt: source, page: 9, name: "Missing") }
    #expect(recovered.all.count == 1)
}
