import CoreGraphics
import Foundation
import Observation

/// The user's own paper: one page, kept as a one-page PDF. `id` is the PDF's asset id, so a page that has it is
/// recognised by its `pdfBacking`.
public struct PaperTemplate: Codable, Hashable, Identifiable, Sendable {
    public let id: AssetRef.ID
    public var name: String
    public let size: PageSize
}

/// `Templates/` in the library folder (ADR-036): `<sha256>.pdf` files and `templates.json` with their names. A page made
/// from one is an ordinary PDF page: the notebook gets its own copy, so it opens, syncs and exports anywhere, and
/// deleting the template changes no page. On this device only.
@MainActor @Observable public final class PaperTemplates {
    public private(set) var all: [PaperTemplate]
    private let dir: URL
    private var listURL: URL { dir.appending(path: "templates.json") }

    public init(rootURL: URL) {
        let dir = rootURL.appending(path: "Templates", directoryHint: .isDirectory)
        self.dir = dir
        let listURL = dir.appending(path: "templates.json")
        if let data = try? Data(contentsOf: listURL), let list = try? JSONDecoder().decode([PaperTemplate].self, from: data) {
            all = list
        } else {
            // No list yet, or a damaged one: the PDFs are what counts; only the names are lost.
            all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "pdf" }.sorted { $0.path < $1.path }
                .compactMap { url in
                    guard let size = try? PDFSupport.pageSizes(CGDataProvider(url: url as CFURL))[0] else { return nil }
                    return PaperTemplate(id: url.deletingPathExtension().lastPathComponent, name: "Template", size: size)
                }
        }
    }

    public func url(for id: PaperTemplate.ID) -> URL { dir.appending(path: "\(id).pdf") }

    /// Takes one page of a PDF as a template; the rest of the file, and what its own annotations hold, stays out.
    /// Reads and draws it off the main actor. Bad files throw `PDFError` and add nothing.
    @discardableResult
    public func add(pdfAt source: URL, page index: Int = 0, rotation: Int = 0, name: String) async throws -> PaperTemplate {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let made = try await Self.extract(source, page: index, rotation: rotation, into: dir)
        let template = PaperTemplate(id: made.id, name: name, size: made.size)
        try save(all.filter { $0.id != template.id } + [template])
        return template
    }

    public func rename(_ id: PaperTemplate.ID, to name: String) throws {
        try save(all.map { $0.id == id ? PaperTemplate(id: id, name: name, size: $0.size) : $0 })
    }

    public func remove(_ id: PaperTemplate.ID) throws {
        try save(all.filter { $0.id != id })
        try? FileManager.default.removeItem(at: url(for: id))
    }

    /// The background a page added next to `page` repeats: its own when that is a template, nothing for a page of an
    /// ordinary PDF.
    public func backing(like page: PageInfo?) -> PDFPageRef? {
        page?.pdfBacking.flatMap { ref in all.contains { $0.id == ref.assetID } ? ref : nil }
    }

    private func save(_ list: [PaperTemplate]) throws {
        try Layout.write(list, to: listURL)
        all = list
    }

    /// `async` and not main-actor isolated, so it runs on a worker thread.
    private nonisolated static func extract(_ source: URL, page index: Int, rotation: Int, into dir: URL) async throws -> (id: String, size: PageSize) {
        let document = try PDFSupport.open(CGDataProvider(url: source as CFURL))
        guard let page = document.page(index: index) else { throw PDFError.pageNotFound(index) }
        let size = PDFSupport.displaySize(page, rotation: rotation)
        guard size.width > 0, size.height > 0 else { throw PDFError.unreadable }
        let temp = StagedAsset.temp(in: dir)
        defer { try? FileManager.default.removeItem(at: temp) }   // a no-op once moved
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(temp as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPage(mediaBox: &box)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        PDFSupport.draw(page, rotation: rotation, in: context)
        context.endPage()
        try ImagePDF.finish(context, temp, pages: 1)
        let id = AssetRef(data: try Data(contentsOf: temp), kind: .pdf).id
        let url = dir.appending(path: "\(id).pdf")
        if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.moveItem(at: temp, to: url) }
        return (id, PageSize(width: size.width, height: size.height))
    }
}
