#if DEBUG
import Foundation
import ImageIO
import MarginCore
import UniformTypeIdentifiers

/// Folders School › Archive and Projects, and an image on the last page (`-MarginFoldersFixture`); optionally a second
/// notebook to select, a generated PDF and a very large page.
@MainActor enum FoldersFixture {
    static var enabled: Bool { TestHooks.current.folders }

    static func seed(library: LibraryStore, document: NotebookDocument) throws {
        guard enabled else { return }
        let school = try library.createFolder(name: "School")
        _ = try library.createFolder(name: "Archive", parent: school.id)
        _ = try library.createFolder(name: "Projects")
        // SelectMoveUITests: a second document to select beside the demo notebook.
        if TestHooks.current.selectMove {
            _ = try library.createNotebook(title: "Lecture Notes", paper: .lined, coverColor: .inkBlue)
        }
        if TestHooks.current.foldersPDF, TestHooks.current.pdfPages > 0 {
            let url = try PDFFixture.make()
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try document.insertPDFPages(data: Data(contentsOf: url))
        }
        if TestHooks.current.largePage {
            _ = try document.addPage(size: PageSize(width: 3000, height: 2000))
        }
        let asset = try document.addAsset(ImageImport.fixture(), kind: .image)
        try document.apply(.add([.image(ImageElement(frame: CGRect(x: 430, y: 380, width: 120, height: 80), assetID: asset.id))]), to: document.notebook.pages.last!.id)
        try document.save()
    }

    /// XCTest's public drag API can hold only at the end of a drag. Replay the continuation while
    /// that touch is still down, through the same preview and commit path as a real moved touch.
    static func continuation(from point: CGPoint) -> CGPoint? {
        guard enabled, TestHooks.current.shapeHoldStretch else { return nil }
        return CGPoint(x: point.x + 120, y: point.y + 80)
    }
}

extension ImageImport {
    /// A small drawing: a hill and a sun.
    static func fixture() throws -> Data {
        guard let context = CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileReadCorruptFile) }
        context.setFillColor(CGColor(red: 0.65, green: 0.84, blue: 0.95, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        context.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.4, alpha: 1))
        context.move(to: CGPoint(x: 0, y: 0)); context.addLine(to: CGPoint(x: 95, y: 125)); context.addLine(to: CGPoint(x: 200, y: 0)); context.fillPath()
        context.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)); context.fillEllipse(in: CGRect(x: 175, y: 105, width: 35, height: 35))
        let bytes = NSMutableData()
        guard let image = context.makeImage(), let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        return bytes as Data
    }
}
#endif
