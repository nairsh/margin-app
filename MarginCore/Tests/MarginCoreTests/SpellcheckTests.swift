import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Knows a few words; records what it was asked.
private final class FakeChecker: SpellChecker {
    let known: Set<String> = ["the", "cell", "end", "notes"]
    var asked: [String] = []

    func check(_ word: String) -> [String]? {
        asked.append(word)
        return known.contains(word.lowercased()) ? nil : ["fix:\(word)"]
    }
}

@Test func misspelledHandwritingComesBackWithBoxesAndSuggestions() {
    func w(_ text: String, _ x: CGFloat) -> IndexedWord { IndexedWord(text: text, rect: CGRect(x: x, y: 0, width: 10, height: 10)) }
    let words = [w("Teh", 0), w("cell", 1), w("(recieve),", 2), w("end.", 3), w("ok", 4), w("42", 5), w("3rd", 6),
                 w("https://example.org", 7), w("www.example", 8), w("me@example.com", 9), w("notes.md", 10),
                 w("Zettelkästen", 11), w("ANKI", 12), w("—", 13), w("Notes", 14)]
    let checker = FakeChecker()
    let found = HandwritingSpellcheck.misspellings(in: words, checker: checker, userDictionary: ["zettelkasten", "Anki"])
    #expect(found == [
        Misspelling(word: "Teh", rect: CGRect(x: 0, y: 0, width: 10, height: 10), suggestions: ["fix:Teh"]),
        Misspelling(word: "recieve", rect: CGRect(x: 2, y: 0, width: 10, height: 10), suggestions: ["fix:recieve"]),
    ])
    // Numbers, URLs, e-mail, file names, short words and dictionary words never reach the checker.
    #expect(checker.asked == ["Teh", "cell", "recieve", "end", "Notes"])
}

@Test func skipRules() {
    for word in ["ab", "a1b", "2024", "http://x.io", "WWW.site", "a@b", "file.txt", "e.g"] {
        #expect(!HandwritingSpellcheck.shouldCheck(word), "\(word)")
    }
    for word in ["abc", "don't", "co-op", "naïve"] { #expect(HandwritingSpellcheck.shouldCheck(word), "\(word)") }
    #expect(HandwritingSpellcheck.dictionaryKey("Naïve") == HandwritingSpellcheck.dictionaryKey("NAIVE"))
}
