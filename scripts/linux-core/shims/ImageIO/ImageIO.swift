@_exported import CoreGraphics
import Foundation

public final class CGImageSource { private init() { appleOnly() } }
public final class CGImageDestination { private init() { appleOnly() } }
public func CGImageSourceCreateWithURL(_ u: CFURL, _ o: CFDictionary?) -> CGImageSource? { appleOnly() }
public func CGImageSourceCreateWithData(_ d: CFData, _ o: CFDictionary?) -> CGImageSource? { appleOnly() }
public func CGImageSourceCreateWithData(_ d: NSMutableData, _ o: CFDictionary?) -> CGImageSource? { appleOnly() }
public func CGImageSourceCreateThumbnailAtIndex(_ s: CGImageSource, _ i: Int, _ o: CFDictionary?) -> CGImage? { appleOnly() }
public func CGImageDestinationCreateWithData(_ d: NSMutableData, _ t: CFString, _ n: Int, _ o: CFDictionary?) -> CGImageDestination? { appleOnly() }
public func CGImageSourceCreateImageAtIndex(_ s: CGImageSource, _ i: Int, _ o: CFDictionary?) -> CGImage? { appleOnly() }
public func CGImageDestinationCreateWithURL(_ u: CFURL, _ t: CFString, _ n: Int, _ o: CFDictionary?) -> CGImageDestination? { appleOnly() }
public func CGImageDestinationAddImage(_ d: CGImageDestination, _ i: CGImage, _ p: CFDictionary?) { appleOnly() }
public func CGImageDestinationFinalize(_ d: CGImageDestination) -> Bool { appleOnly() }
public func CGImageSourceGetType(_ s: CGImageSource) -> CFString? { appleOnly() }
public func CGImageSourceGetCount(_ s: CGImageSource) -> Int { appleOnly() }
public func CGImageSourceCopyPropertiesAtIndex(_ s: CGImageSource, _ i: Int, _ o: CFDictionary?) -> CFDictionary? { appleOnly() }
public let kCGImagePropertyPixelWidth: CFString = "", kCGImagePropertyPixelHeight: CFString = ""
public let kCGImageSourceShouldCache: CFString = "", kCGImageSourceCreateThumbnailFromImageAlways: CFString = ""
public let kCGImageSourceCreateThumbnailWithTransform: CFString = "", kCGImageSourceThumbnailMaxPixelSize: CFString = ""
public let kCGImageDestinationLossyCompressionQuality: CFString = "", kCGImagePropertyOrientation: CFString = ""
