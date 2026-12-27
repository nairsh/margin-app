import Foundation

// MARK: Plain values (real)

public final class CGColorSpace: @unchecked Sendable {
    public static let sRGB: CFString = "kCGColorSpaceSRGB"
    public static let displayP3: CFString = "kCGColorSpaceDisplayP3"
    public let name: CFString?
    public init?(name: CFString) { self.name = name }
}
public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace(name: "kCGColorSpaceDeviceRGB")! }
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace(name: "kCGColorSpaceDeviceGray")! }

public final class CGColor: Hashable, @unchecked Sendable {
    private let rgba: [CGFloat]
    public init(srgbRed r: CGFloat, green g: CGFloat, blue b: CGFloat, alpha a: CGFloat) { rgba = [r, g, b, a] }
    public init(gray: CGFloat, alpha: CGFloat) { rgba = [gray, gray, gray, alpha] }
    public var components: [CGFloat]? { rgba }
    public var numberOfComponents: Int { 4 }
    public var alpha: CGFloat { rgba[3] }
    public static func == (l: CGColor, r: CGColor) -> Bool { l.rgba == r.rgba }
    public func hash(into h: inout Hasher) { h.combine(rgba) }
}

public enum CGImageAlphaInfo: UInt32, Sendable {
    case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly
}
public struct CGBitmapInfo: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
}
public enum CGColorRenderingIntent: Int32, Sendable { case defaultIntent, absoluteColorimetric, relativeColorimetric, perceptual, saturation }
public enum CGBlendMode: Int32, Sendable { case normal, multiply, screen, overlay, darken, lighten, copy = 17, clear = 16 }
public enum CGInterpolationQuality: Int32, Sendable { case `default`, none, low, medium, high }
public enum CGPDFBox: Int32, Sendable { case mediaBox, cropBox, bleedBox, trimBox, artBox }

public final class CGDataProvider {
    let bytes: Data
    public init?(data: CFData) { bytes = data }
    public init?(data: NSData) { bytes = Data(referencing: data) }
    public init?(url: CFURL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        bytes = data
    }
    public var data: CFData? { bytes }
}
public final class CGDataConsumer {
    let target: CFMutableData
    public init?(data: CFMutableData) { target = data }
}

// MARK: Drawing (crashes: see Stub.swift). Only a PDF of blank pages can be made (BlankPDF.swift).

public final class CGImage: @unchecked Sendable {
    private init() { appleOnly() }
    public init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: CGBitmapInfo,
                 provider: CGDataProvider, decode: UnsafePointer<CGFloat>?, shouldInterpolate: Bool, intent: CGColorRenderingIntent) { appleOnly() }
    public var width: Int { appleOnly() }
    public var height: Int { appleOnly() }
    public var alphaInfo: CGImageAlphaInfo { appleOnly() }
    public var bytesPerRow: Int { appleOnly() }
    public var dataProvider: CGDataProvider? { appleOnly() }
    public func cropping(to: CGRect) -> CGImage? { appleOnly() }
}

public final class CGContext {
    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) { appleOnly("CGContext(bitmap)") }
    public init?(consumer: CGDataConsumer, mediaBox: UnsafePointer<CGRect>?, _ info: CFDictionary?) {
        guard info == nil, let mediaBox else { appleOnly("CGContext(PDF) with options") }
        target = consumer.target
        box = mediaBox.pointee
    }
    private let target: CFMutableData
    private let box: CGRect
    private var blank = BlankPDF()
    public init?(_ url: CFURL, mediaBox: UnsafePointer<CGRect>?, _ info: CFDictionary?) { appleOnly("CGContext(PDF)") }
    public var textMatrix: CGAffineTransform { get { appleOnly() } set { appleOnly() } }
    public var textPosition: CGPoint { get { appleOnly() } set { appleOnly() } }
    public var interpolationQuality: CGInterpolationQuality { get { appleOnly() } set { appleOnly() } }
    public var ctm: CGAffineTransform { appleOnly() }
    public var data: UnsafeMutableRawPointer? { appleOnly() }
    public var width: Int { appleOnly() }
    public var height: Int { appleOnly() }
    public var bytesPerRow: Int { appleOnly() }
    public func saveGState() { appleOnly() }
    public func restoreGState() { appleOnly() }
    public func translateBy(x: CGFloat, y: CGFloat) { appleOnly() }
    public func scaleBy(x: CGFloat, y: CGFloat) { appleOnly() }
    public func rotate(by: CGFloat) { appleOnly() }
    public func concatenate(_ t: CGAffineTransform) { appleOnly() }
    public func clip(using: CGPathFillRule = .winding) { appleOnly() }
    public func clip(to: CGRect) { appleOnly() }
    public func addPath(_ p: CGPath) { appleOnly() }
    public func addRect(_ r: CGRect) { appleOnly() }
    public func addEllipse(in: CGRect) { appleOnly() }
    public func fillPath(using: CGPathFillRule = .winding) { appleOnly() }
    public func strokePath() { appleOnly() }
    public func fill(_ r: CGRect) { appleOnly() }
    public func fill(_ r: [CGRect]) { appleOnly() }
    public func fillEllipse(in: CGRect) { appleOnly() }
    public func stroke(_ r: CGRect) { appleOnly() }
    public func clear(_ r: CGRect) { appleOnly() }
    public func strokeLineSegments(between: [CGPoint]) { appleOnly() }
    public func setFillColor(_ c: CGColor) { appleOnly() }
    public func setFillColor(gray: CGFloat, alpha: CGFloat) { appleOnly() }
    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { appleOnly() }
    public func setStrokeColor(_ c: CGColor) { appleOnly() }
    public func setStrokeColor(gray: CGFloat, alpha: CGFloat) { appleOnly() }
    public func setStrokeColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { appleOnly() }
    public func setLineWidth(_ w: CGFloat) { appleOnly() }
    public func setAlpha(_ a: CGFloat) { appleOnly() }
    public func setBlendMode(_ m: CGBlendMode) { appleOnly() }
    public func draw(_ i: CGImage, in: CGRect, byTiling: Bool = false) { appleOnly() }
    public func drawPDFPage(_ p: CGPDFPage) { appleOnly() }
    public func makeImage() -> CGImage? { appleOnly() }
    public func beginPage(mediaBox: UnsafePointer<CGRect>?) { appleOnly() }
    public func endPage() { appleOnly() }
    public func beginPDFPage(_ info: CFDictionary?) {
        guard info == nil else { appleOnly("beginPDFPage with page options") }
        blank.pages.append(box)
    }
    public func endPDFPage() {}
    public func closePDF() { target.append(blank.encoded()) }
    public func addDestination(_ name: CFString, at: CGPoint) { appleOnly() }
    public func setDestination(_ name: CFString, for: CGRect) { appleOnly() }
    public func setURL(_ url: CFURL, for: CGRect) { appleOnly() }
}

// MARK: PDF (crashes)

public let kCGPDFContextTitle: CFString = "Title"
public let kCGPDFContextCreator: CFString = "Creator"
public let kCGPDFContextMediaBox: CFString = "MediaBox"
public let kCGPDFContextCropBox: CFString = "CropBox"
public let kCGPDFContextArtBox: CFString = "ArtBox"
public let kCGPDFContextUserPassword: CFString = "UserPassword"
public let kCGPDFContextOwnerPassword: CFString = "OwnerPassword"
public let kCGPDFContextAllowsPrinting: CFString = "AllowsPrinting"
public let kCGPDFOutlineTitle: CFString = "Title"
public let kCGPDFOutlineChildren: CFString = "Children"
public let kCGPDFOutlineDestination: CFString = "Destination"

public func CGPDFContextSetOutline(_ c: CGContext, _ outline: CFDictionary?) { appleOnly() }

public final class CGPDFDocument: @unchecked Sendable {
    private let file: BlankPDF
    public init?(_ provider: CGDataProvider) { file = BlankPDF(provider.bytes) }
    public init?(_ url: CFURL) { appleOnly("CGPDFDocument(url)") }
    public var numberOfPages: Int { file.pages.count }
    public var isEncrypted: Bool { false }
    public var isUnlocked: Bool { true }
    public var outline: CFDictionary? { nil }   // BlankPDF writes none
    public var catalog: CGPDFDictionaryRef? { appleOnly() }
    public var info: CGPDFDictionaryRef? { appleOnly() }
    public func unlockWithPassword(_ p: String) -> Bool { true }
    public func page(at n: Int) -> CGPDFPage? { n >= 1 && n <= file.pages.count ? CGPDFPage(box: file.pages[n - 1], number: n) : nil }
}
public final class CGPDFPage: @unchecked Sendable {
    private let box: CGRect
    public let pageNumber: Int
    init(box: CGRect, number: Int) { self.box = box; pageNumber = number }
    public var rotationAngle: Int32 { 0 }
    public var dictionary: CGPDFDictionaryRef? { appleOnly() }
    public func getBoxRect(_ b: CGPDFBox) -> CGRect { box }   // no other box is written, so all default to the media box
    public func getDrawingTransform(_ b: CGPDFBox, rect: CGRect, rotate: Int32, preserveAspectRatio: Bool) -> CGAffineTransform { appleOnly() }
}

public typealias CGPDFReal = CGFloat
public typealias CGPDFInteger = Int
public typealias CGPDFDictionaryRef = OpaquePointer
public typealias CGPDFArrayRef = OpaquePointer
public typealias CGPDFStringRef = OpaquePointer
public typealias CGPDFStreamRef = OpaquePointer
public typealias CGPDFObjectRef = OpaquePointer
public typealias CGPDFScannerRef = OpaquePointer
public typealias CGPDFContentStreamRef = OpaquePointer
public typealias CGPDFOperatorTableRef = OpaquePointer
public typealias CGPDFOperatorCallback = @convention(c) (CGPDFScannerRef, UnsafeMutableRawPointer?) -> Void
public enum CGPDFObjectType: Int32, Sendable { case null = 1, boolean, integer, real, name, string, array, dictionary, stream }

public typealias CGPDFName = UnsafePointer<CChar>
public func CGPDFOperatorTableCreate() -> CGPDFOperatorTableRef? { appleOnly() }
public func CGPDFOperatorTableSetCallback(_ t: CGPDFOperatorTableRef, _ n: CGPDFName, _ c: @escaping CGPDFOperatorCallback) { appleOnly() }
public func CGPDFOperatorTableRelease(_ t: CGPDFOperatorTableRef?) { appleOnly() }
public func CGPDFScannerCreate(_ c: CGPDFContentStreamRef, _ t: CGPDFOperatorTableRef?, _ i: UnsafeMutableRawPointer?) -> CGPDFScannerRef { appleOnly() }
@discardableResult public func CGPDFScannerScan(_ s: CGPDFScannerRef) -> Bool { appleOnly() }
public func CGPDFScannerRelease(_ s: CGPDFScannerRef?) { appleOnly() }
public func CGPDFScannerGetContentStream(_ s: CGPDFScannerRef) -> CGPDFContentStreamRef { appleOnly() }
public func CGPDFScannerPopString(_ s: CGPDFScannerRef, _ v: UnsafeMutablePointer<CGPDFStringRef?>?) -> Bool { appleOnly() }
public func CGPDFScannerPopArray(_ s: CGPDFScannerRef, _ v: UnsafeMutablePointer<CGPDFArrayRef?>?) -> Bool { appleOnly() }
public func CGPDFScannerPopName(_ s: CGPDFScannerRef, _ v: UnsafeMutablePointer<CGPDFName?>?) -> Bool { appleOnly() }
public func CGPDFContentStreamCreateWithPage(_ p: CGPDFPage) -> CGPDFContentStreamRef { appleOnly() }
public func CGPDFContentStreamCreateWithStream(_ s: CGPDFStreamRef, _ r: CGPDFDictionaryRef, _ p: CGPDFContentStreamRef?) -> CGPDFContentStreamRef { appleOnly() }
public func CGPDFContentStreamGetResource(_ c: CGPDFContentStreamRef, _ k: CGPDFName, _ n: CGPDFName) -> CGPDFObjectRef? { appleOnly() }
public func CGPDFContentStreamRelease(_ c: CGPDFContentStreamRef?) { appleOnly() }
public func CGPDFStreamGetDictionary(_ s: CGPDFStreamRef) -> CGPDFDictionaryRef? { appleOnly() }
public func CGPDFStringGetBytePtr(_ s: CGPDFStringRef) -> UnsafePointer<UInt8>? { appleOnly() }
public func CGPDFStringGetLength(_ s: CGPDFStringRef) -> Int { appleOnly() }
public func CGPDFStringCopyTextString(_ s: CGPDFStringRef) -> CFString? { appleOnly() }
public func CGPDFObjectGetValue(_ o: CGPDFObjectRef, _ t: CGPDFObjectType, _ v: UnsafeMutableRawPointer?) -> Bool { appleOnly() }
public func CGPDFArrayGetCount(_ a: CGPDFArrayRef) -> Int { appleOnly() }
public func CGPDFArrayGetObject(_ a: CGPDFArrayRef, _ i: Int, _ v: UnsafeMutablePointer<CGPDFObjectRef?>?) -> Bool { appleOnly() }
public func CGPDFArrayGetNumber(_ a: CGPDFArrayRef, _ i: Int, _ v: UnsafeMutablePointer<CGPDFReal>?) -> Bool { appleOnly() }
public func CGPDFArrayGetName(_ a: CGPDFArrayRef, _ i: Int, _ v: UnsafeMutablePointer<CGPDFName?>?) -> Bool { appleOnly() }
public func CGPDFArrayGetString(_ a: CGPDFArrayRef, _ i: Int, _ v: UnsafeMutablePointer<CGPDFStringRef?>?) -> Bool { appleOnly() }
public func CGPDFArrayGetDictionary(_ a: CGPDFArrayRef, _ i: Int, _ v: UnsafeMutablePointer<CGPDFDictionaryRef?>?) -> Bool { appleOnly() }
public func CGPDFDictionaryGetObject(_ d: CGPDFDictionaryRef, _ k: CGPDFName, _ v: UnsafeMutablePointer<CGPDFObjectRef?>?) -> Bool { appleOnly() }
public func CGPDFDictionaryGetName(_ d: CGPDFDictionaryRef, _ k: CGPDFName, _ v: UnsafeMutablePointer<CGPDFName?>?) -> Bool { appleOnly() }
public func CGPDFDictionaryGetString(_ d: CGPDFDictionaryRef, _ k: CGPDFName, _ v: UnsafeMutablePointer<CGPDFStringRef?>?) -> Bool { appleOnly() }
public func CGPDFDictionaryGetArray(_ d: CGPDFDictionaryRef, _ k: CGPDFName, _ v: UnsafeMutablePointer<CGPDFArrayRef?>?) -> Bool { appleOnly() }
public func CGPDFDictionaryGetDictionary(_ d: CGPDFDictionaryRef, _ k: CGPDFName, _ v: UnsafeMutablePointer<CGPDFDictionaryRef?>?) -> Bool { appleOnly() }
