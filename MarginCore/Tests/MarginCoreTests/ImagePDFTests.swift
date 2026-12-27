import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MarginCore

/// A solid image; `orientation` 6 is a phone held upright (its pixels lie on their side).
private func imageData(width: Int, height: Int, type: String = "public.jpeg", alpha: Bool = false, orientation: Int = 1) throws -> Data {
    let info = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.1, alpha: alpha ? 0.5 : 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let out = NSMutableData()
    let target = try #require(CGImageDestinationCreateWithData(out, type as CFString, 1, nil))
    CGImageDestinationAddImage(target, try #require(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
    try #require(CGImageDestinationFinalize(target))
    return out as Data
}

@Test @MainActor func imagesBecomeOnePagePerImageUprightAndA4Long() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ImagePDFTests-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let pdf = root.appending(path: "Photos.pdf")
    try await ImagePDF.write([imageData(width: 400, height: 200), imageData(width: 400, height: 200, orientation: 6),
                              imageData(width: 100, height: 100, type: "public.png", alpha: true)], to: pdf)

    let store = try freshStore(root.appending(path: "Library"))
    let summary = try await store.importPDF(at: pdf, title: "Photos")
    let sizes = try store.openNotebook(summary.id).notebook.pages.map(\.size)
    #expect(sizes == [PageSize(width: 842, height: 421), PageSize(width: 421, height: 842), PageSize(width: 842, height: 842)])
}

@Test func aPhotoIsStoredAsJPEG() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ImagePDFTests-\(UUID()).pdf")
    defer { try? FileManager.default.removeItem(at: url) }
    // Noise: it can't be packed without loss, so only JPEG makes it small.
    let side = 1000
    var state: UInt64 = 1
    var pixels = (0..<side * side * 4).map { _ -> UInt8 in state = state &* 6_364_136_223_846_793_005 &+ 1; return UInt8(state >> 56) }
    let context = try #require(CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let out = NSMutableData()
    let target = try #require(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(target))
    try await ImagePDF.write([out as Data], to: url)
    let bytes = try Data(contentsOf: url).count
    #expect(bytes < side * side * 2, "unpacked it is 3 MB: \(bytes)")
}

@Test func everyPageOfATIFFBecomesAPage() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ImagePDFTests-\(UUID()).pdf")
    defer { try? FileManager.default.removeItem(at: url) }
    let one = try #require(CGImageSourceCreateWithData(imageData(width: 200, height: 100) as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    let out = NSMutableData()
    let target = try #require(CGImageDestinationCreateWithData(out, "public.tiff" as CFString, 3, nil))
    for _ in 0..<3 { CGImageDestinationAddImage(target, one, nil) }
    try #require(CGImageDestinationFinalize(target))
    try await ImagePDF.write([out as Data], to: url)
    #expect(CGPDFDocument(url as CFURL)?.numberOfPages == 3)
}

@Test func notAnImageIsRefused() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ImagePDFTests-\(UUID()).pdf")
    defer { try? FileManager.default.removeItem(at: url) }
    await #expect(throws: PDFError.unreadableImage) { try await ImagePDF.write([Data("no".utf8)], to: url) }
}
