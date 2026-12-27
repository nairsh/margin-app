@_exported import CoreGraphics
import Foundation

// CoreText measures and draws with Apple's fonts, so everything that would produce a number crashes.

public typealias CGGlyph = UInt16
public final class CTFont: @unchecked Sendable { private init() { appleOnly() } }
public final class CTFontDescriptor: @unchecked Sendable { private init() { appleOnly() } }
public final class CTParagraphStyle: @unchecked Sendable { private init() { appleOnly() } }
public final class CTFramesetter: @unchecked Sendable { private init() { appleOnly() } }
public final class CTFrame: @unchecked Sendable { private init() { appleOnly() } }
public final class CTLine: @unchecked Sendable { private init() { appleOnly() } }
public final class CTRun: @unchecked Sendable { private init() { appleOnly() } }

public let kCTFontAttributeName: CFString = "NSFont"
public let kCTForegroundColorAttributeName: CFString = "CTForegroundColor"
public let kCTParagraphStyleAttributeName: CFString = "NSParagraphStyle"
public let kCTFontFamilyNameAttribute: CFString = "NSFontFamilyAttribute"

public struct CTFontSymbolicTraits: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let traitItalic = CTFontSymbolicTraits(rawValue: 1 << 0)
    public static let traitBold = CTFontSymbolicTraits(rawValue: 1 << 1)
}
public enum CTFontUIFontType: UInt32, Sendable { case user, userFixedPitch, system, emphasizedSystem }
public enum CTTextAlignment: UInt8, Sendable { case left, right, center, justified, natural }
public enum CTParagraphStyleSpecifier: UInt32, Sendable { case alignment }
public struct CTParagraphStyleSetting {
    public init(spec: CTParagraphStyleSpecifier, valueSize: Int, value: UnsafeRawPointer) {}
}

public func CTParagraphStyleCreate(_ s: UnsafePointer<CTParagraphStyleSetting>?, _ n: Int) -> CTParagraphStyle { appleOnly() }
public func CTFontCreateWithName(_ n: CFString, _ s: CGFloat, _ m: UnsafePointer<CGAffineTransform>?) -> CTFont { appleOnly() }
public func CTFontCreateUIFontForLanguage(_ t: CTFontUIFontType, _ s: CGFloat, _ l: CFString?) -> CTFont? { appleOnly() }
public func CTFontDescriptorCreateWithAttributes(_ a: CFDictionary) -> CTFontDescriptor { appleOnly() }
public func CTFontCreateWithFontDescriptor(_ d: CTFontDescriptor, _ s: CGFloat, _ m: UnsafePointer<CGAffineTransform>?) -> CTFont { appleOnly() }
public func CTFontCreateCopyWithSymbolicTraits(_ f: CTFont, _ s: CGFloat, _ m: UnsafePointer<CGAffineTransform>?, _ v: CTFontSymbolicTraits, _ k: CTFontSymbolicTraits) -> CTFont? { appleOnly() }
public func CTFontCopyFamilyName(_ f: CTFont) -> CFString { appleOnly() }
public func CTFontGetSymbolicTraits(_ f: CTFont) -> CTFontSymbolicTraits { appleOnly() }
public func CTFontGetSize(_ f: CTFont) -> CGFloat { appleOnly() }
public func CTFontGetAscent(_ f: CTFont) -> CGFloat { appleOnly() }
public func CTFontGetDescent(_ f: CTFont) -> CGFloat { appleOnly() }
public func CTFontGetXHeight(_ f: CTFont) -> CGFloat { appleOnly() }
public func CTFontGetUnderlinePosition(_ f: CTFont) -> CGFloat { appleOnly() }
public func CTFontGetUnderlineThickness(_ f: CTFont) -> CGFloat { appleOnly() }
public func CTFontCreatePathForGlyph(_ f: CTFont, _ g: CGGlyph, _ m: UnsafePointer<CGAffineTransform>?) -> CGPath? { appleOnly() }
public func CTFramesetterCreateWithAttributedString(_ s: NSAttributedString) -> CTFramesetter { appleOnly() }
public func CTFramesetterCreateFrame(_ f: CTFramesetter, _ r: CFRange, _ p: CGPath, _ a: CFDictionary?) -> CTFrame { appleOnly() }
public func CTFramesetterSuggestFrameSizeWithConstraints(_ f: CTFramesetter, _ r: CFRange, _ a: CFDictionary?, _ c: CGSize, _ o: UnsafeMutablePointer<CFRange>?) -> CGSize { appleOnly() }
public func CTFrameGetLines(_ f: CTFrame) -> CFArray { appleOnly() }
public func CTFrameGetLineOrigins(_ f: CTFrame, _ r: CFRange, _ o: UnsafeMutablePointer<CGPoint>) { appleOnly() }
public func CTFrameDraw(_ f: CTFrame, _ c: CGContext) { appleOnly() }
public func CTLineCreateWithAttributedString(_ s: NSAttributedString) -> CTLine { appleOnly() }
public func CTLineDraw(_ l: CTLine, _ c: CGContext) { appleOnly() }
public func CTLineGetGlyphRuns(_ l: CTLine) -> CFArray { appleOnly() }
public func CTLineGetOffsetForStringIndex(_ l: CTLine, _ i: CFIndex, _ o: UnsafeMutablePointer<CGFloat>?) -> CGFloat { appleOnly() }
public func CTRunGetAttributes(_ r: CTRun) -> CFDictionary { appleOnly() }
public func CTRunGetGlyphCount(_ r: CTRun) -> CFIndex { appleOnly() }
public func CTRunGetGlyphs(_ r: CTRun, _ n: CFRange, _ b: UnsafeMutablePointer<CGGlyph>) { appleOnly() }
public func CTRunGetPositions(_ r: CTRun, _ n: CFRange, _ b: UnsafeMutablePointer<CGPoint>) { appleOnly() }
public func CTRunGetStringRange(_ r: CTRun) -> CFRange { appleOnly() }
public func CTRunGetTypographicBounds(_ r: CTRun, _ n: CFRange, _ a: UnsafeMutablePointer<CGFloat>?, _ d: UnsafeMutablePointer<CGFloat>?, _ l: UnsafeMutablePointer<CGFloat>?) -> Double { appleOnly() }
