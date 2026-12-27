import Foundation

// Reads what is left of a damaged JSON file (ADR-032).

enum JSONSalvage {
    /// `data` when it parses, else its longest start that does, with the open brackets closed (`whole` = false).
    /// nil: nothing of it can be read.
    static func readable(_ data: Data) -> (data: Data, whole: Bool)? {
        func parses(_ d: Data) -> Bool { (try? JSONSerialization.jsonObject(with: d)) != nil }
        if parses(data) { return (data, true) }
        // Places where the text so far is complete once its open brackets are closed: before a comma, after a bracket.
        let bytes = [UInt8](data)
        var cuts: [Int] = []
        scan(bytes[...]) { cuts.append($0) }
        // If a longer start parses, every shorter one does.
        var best: Data?, lo = 0, hi = cuts.count
        while lo < hi {
            let mid = (lo + hi) / 2, start = bytes[..<cuts[mid]]
            let closed = Data(start) + scan(start) { _ in }.reversed()
            if parses(closed) { best = closed; lo = mid + 1 } else { hi = mid }
        }
        return best.map { ($0, false) }
    }

    /// Walks the text, reports the cuts, and returns the closing brackets still owed at its end. Stops at a bracket
    /// that doesn't match.
    @discardableResult
    private static func scan(_ bytes: ArraySlice<UInt8>, cut: (Int) -> Void) -> [UInt8] {
        var open: [UInt8] = [], inString = false, escaped = false
        for (i, b) in zip(bytes.indices, bytes) {
            if inString {
                if escaped { escaped = false } else if b == UInt8(ascii: "\\") { escaped = true } else if b == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch b {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"): open.append(UInt8(ascii: "}"))
            case UInt8(ascii: "["): open.append(UInt8(ascii: "]"))
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                guard open.popLast() == b else { return open }
                cut(i + 1)
                if open.isEmpty { return open }   // the end of the document: anything after it is garbage
            case UInt8(ascii: ","): cut(i)
            default: break
            }
        }
        return open
    }
}

/// Decodes a value or nothing, so one bad item doesn't take the whole list with it.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    func salvage<T: Decodable>(_ type: T.Type, _ key: Key) -> T? { try? decode(type, forKey: key) }
    /// `lost`: the list, or an item of it, is missing or can't be read.
    func salvage<T: Decodable>(listOf type: T.Type, _ key: Key) -> (items: [T], lost: Bool) {
        guard let list = salvage([Lossy<T>].self, key) else { return ([], true) }
        let items = list.compactMap(\.value)
        return (items, items.count < list.count)
    }
    func salvage<T: Decodable>(mapOf type: T.Type, _ key: Key) -> [String: T] {
        (salvage([String: Lossy<T>].self, key) ?? [:]).compactMapValues(\.value)
    }
}
