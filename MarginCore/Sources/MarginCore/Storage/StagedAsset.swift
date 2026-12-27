import CoreGraphics
import Foundation

/// An asset whose bytes are already hashed and written, under a temp name in the notebook's `assets/`.
/// `commit` gives it its real name, one rename. Never committed (cancelled, notebook deleted, edit refused): the temp
/// file goes with this object, and one left by a crash is swept when the notebook opens (`Layout.sweepStaleAssetTemps`).
public final class StagedAsset: Sendable {
    public let ref: AssetRef
    let temp: URL
    private let url: URL

    static func temp(in dir: URL) -> URL { dir.appending(path: ".\(UUID().uuidString).tmp") }

    init(ref: AssetRef, dir: URL, temp: URL? = nil) {
        self.ref = ref
        self.temp = temp ?? Self.temp(in: dir)
        url = dir.appending(path: ref.id)
    }

    deinit { try? FileManager.default.removeItem(at: temp) }   // a no-op once moved

    /// These bytes are in the notebook already (the same file imported before).
    var isStored: Bool { FileManager.default.fileExists(atPath: url.path) }

    func commit() throws {
        // Stored already, or a race lost to the same bytes: the temp copy isn't needed.
        if isStored { try? FileManager.default.removeItem(at: temp); return }
        do { try FileManager.default.moveItem(at: temp, to: url) } catch {
            guard isStored else { throw error }
            try? FileManager.default.removeItem(at: temp)
        }
    }
}

/// A PDF that is copied, hashed and checked, waiting to become pages (`LibraryStore.importPDF(at:)`,
/// `NotebookDocument.insertPDFPages(_:after:)`).
public struct PreparedPDF: Sendable {
    let asset: StagedAsset
    /// Each page's shown size; never empty.
    let sizes: [PageSize]

    func pages() -> [PageInfo] {
        sizes.enumerated().map { PageInfo(size: $1, pdfBacking: PDFPageRef(assetID: asset.ref.id, pageIndex: $0)) }
    }

    /// `async` and not main-actor isolated, so it runs on a worker thread. `package` must exist.
    static func read(_ url: URL, into package: URL) async throws -> PreparedPDF {
        let asset = try Layout.stageAsset(copying: url, kind: .pdf, in: package)
        // Our own copy, so the parser may map it: nothing else changes or evicts it.
        return PreparedPDF(asset: asset, sizes: try PDFSupport.pageSizes(CGDataProvider(url: asset.temp as CFURL)))
    }
}
