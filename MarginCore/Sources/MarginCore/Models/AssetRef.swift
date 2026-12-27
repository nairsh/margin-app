import CryptoKit
import Foundation

/// A file (PDF, image) a notebook depends on. The id is the SHA-256 of the bytes,
/// so the same file imported twice is stored once.
public struct AssetRef: Identifiable, Codable, Hashable, Sendable {
    /// A label only (never persisted in the package); the export manifest writes it (docs/format.md).
    public enum Kind: String, Codable, Sendable { case pdf, image, audio }

    /// Lowercase hex SHA-256 of the file contents.
    public let id: String
    public var kind: Kind
    public var byteCount: Int

    public init(data: Data, kind: Kind) {
        self.id = SHA256.hash(data: data).hex
        self.kind = kind
        self.byteCount = data.count
    }

    /// For a file hashed in pieces (`Layout.storeAsset(fileAt:)`).
    init(id: String, kind: Kind, byteCount: Int) {
        self.id = id
        self.kind = kind
        self.byteCount = byteCount
    }
}

/// Points a page at one page of an imported PDF.
public struct PDFPageRef: Hashable, Sendable {
    public var assetID: AssetRef.ID
    /// Zero-based page index inside the PDF.
    public var pageIndex: Int
    /// Clockwise quarter turns (0...3) the user added on top of the PDF page's own `/Rotate` ("Rotate page",
    /// ADR-028). The page's `size` is already swapped for odd values. Notebook format 5.
    public var rotation: Int = 0

    public init(assetID: AssetRef.ID, pageIndex: Int, rotation: Int = 0) {
        self.assetID = assetID
        self.pageIndex = pageIndex
        self.rotation = PageRotation.normalized(rotation)
    }
}

/// Hand-written so an unrotated page encodes byte-identically to format 4: `rotation` is written only when set.
extension PDFPageRef: Codable {
    private enum CodingKeys: String, CodingKey { case assetID, pageIndex, rotation }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assetID = try c.decode(AssetRef.ID.self, forKey: .assetID)
        pageIndex = try c.decode(Int.self, forKey: .pageIndex)
        rotation = PageRotation.normalized(try c.decodeIfPresent(Int.self, forKey: .rotation) ?? 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(assetID, forKey: .assetID)
        try c.encode(pageIndex, forKey: .pageIndex)
        if rotation != 0 { try c.encode(rotation, forKey: .rotation) }
    }
}

extension SHA256.Digest {
    /// Lowercase hex.
    var hex: String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in self { out.append(digits[Int(byte >> 4)]); out.append(digits[Int(byte & 0x0F)]) }
        return String(decoding: out, as: UTF8.self)
    }
}
