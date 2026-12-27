import CoreGraphics
import Foundation
import ImageIO

/// Photos and scans become notebooks the way PDFs do: one page per image, the image behind the ink. So they can be
/// written on, zoomed, exported and synced with no code of their own.
public enum ImagePDF {
    /// 300 dpi on A4: sharp when zoomed and printed, and a fraction of a camera's 48 megapixels.
    static let maxPixels = 3508
    /// Twice the largest camera there is (200 megapixels).
    static let pixelLimit = 400_000_000
    /// The long side of every page, in points (A4).
    static let longSide: CGFloat = 842

    /// Writes a PDF with one page per image, upright, in order; a TIFF can hold several (a fax, an old scanner). Throws
    /// `PDFError.unreadableImage` for data that isn't an image, and stops between images when the task is cancelled; what
    /// was written until then is the caller's to delete.
    /// `async` and not main-actor isolated, so it runs on a worker thread.
    public static func write(_ images: some Sequence<Data>, to url: URL) async throws {
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else { throw CocoaError(.fileWriteUnknown) }
        var images = images.makeIterator(), pages = 0   // a lazy sequence makes each image inside the pool
        while try autoreleasepool(invoking: {
            guard let data = images.next() else { return false }
            pages += try add(data, to: context)
            return true
        }) {}
        try finish(context, url, pages: pages)
    }

    /// CoreGraphics doesn't report a failed write (a full disk): the file is read back.
    static func finish(_ context: CGContext, _ url: URL, pages: Int) throws {
        context.closePDF()
        guard CGPDFDocument(url as CFURL)?.numberOfPages == pages else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    /// Returns how many pages it made.
    private static func add(_ data: Data, to context: CGContext) throws -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw PDFError.unreadableImage
        }
        // Not for others: a GIF's frames or a HEIC's previews aren't pages.
        let pages = CGImageSourceGetType(source) as String? == "public.tiff" ? CGImageSourceGetCount(source) : 1
        for page in 0..<max(1, pages) {
            try Task.checkCancellation()
            // A small file can unpack to more memory than an iPad has.
            let size = CGImageSourceCopyPropertiesAtIndex(source, page, nil) as? [CFString: Any]
            if let width = size?[kCGImagePropertyPixelWidth] as? Int, let height = size?[kCGImagePropertyPixelHeight] as? Int,
               width.multipliedReportingOverflow(by: height).overflow || width * height > pixelLimit { throw PDFError.imageTooLarge }
            try autoreleasepool {
                guard let image = upright(source, page) else { throw PDFError.unreadableImage }
                let scale = longSide / CGFloat(max(image.width, image.height))
                var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                context.beginPage(mediaBox: &box)
                context.interpolationQuality = .high
                context.draw(image, in: box)
                context.endPage()
            }
        }
        return max(1, pages)
    }

    /// Turned as the camera's orientation says, at most `maxPixels` long, and as JPEG where it has no transparency:
    /// CoreGraphics copies JPEG bytes into the PDF as they are, but stores anything else uncompressed or nearly so.
    private static func upright(_ source: CGImageSource, _ index: Int) -> CGImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary) else { return nil }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: break
        default: return image
        }
        let jpeg = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(target), let small = CGImageSourceCreateWithData(jpeg, nil) else { return image }
        return CGImageSourceCreateImageAtIndex(small, 0, nil) ?? image
    }
}
