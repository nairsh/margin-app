import CoreGraphics
import Foundation

/// A spelling dictionary. The App implements it with the system checker (`UITextChecker` / `NSSpellChecker`),
/// which core can't import.
public protocol SpellChecker {
    /// nil when `word` is spelled correctly; otherwise suggestions, best first (possibly none).
    func check(_ word: String) -> [String]?
}

public struct Misspelling: Hashable, Sendable {
    /// The word as checked (surrounding punctuation removed).
    public var word: String
    /// Where it is on the page, in page points: the OCR box.
    public var rect: CGRect
    public var suggestions: [String]
}

/// Spellcheck of recognised handwriting: pure logic over OCR words with boxes (`SearchIndex.words`, source
/// `.handwriting`). Skips what a checker gets wrong: numbers, URLs and e-mail addresses, words under 3 letters,
/// and the user's own words.
public enum HandwritingSpellcheck {
    public static func misspellings(in words: [IndexedWord], checker: some SpellChecker,
                                    userDictionary: Set<String> = []) -> [Misspelling] {
        let known = Set(userDictionary.map(dictionaryKey))
        return words.compactMap { w in
            let word = w.text.trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines))
            guard shouldCheck(word), !known.contains(dictionaryKey(word)), let suggestions = checker.check(word) else { return nil }
            return Misspelling(word: word, rect: w.rect, suggestions: suggestions)
        }
    }

    /// How user-dictionary words are compared: case and accents ignored.
    public static func dictionaryKey(_ word: String) -> String {
        word.folded
    }

    static func shouldCheck(_ word: String) -> Bool {
        guard word.count >= 3, !word.contains(where: \.isNumber) else { return false }
        let lower = word.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") || lower.contains("@") { return false }
        // example.com, notes.md: a dot between letters inside the word.
        if let dot = word.firstIndex(of: "."), dot != word.startIndex, word.index(after: dot) != word.endIndex { return false }
        return true
    }
}
