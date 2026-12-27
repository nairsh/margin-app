import MarginCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The misspelled word whose suggestions are showing.
struct SpellingTarget: Hashable {
    let pageID: UUID
    let word: Misspelling

    /// Where a tap opens the suggestions: the word's lower quarter and the dotted line just under it.
    static func tapZone(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: rect.maxY - rect.height / 4, width: rect.width, height: rect.height / 4 + 10)
    }
}

/// The system dictionary (`UITextChecker` / `NSSpellChecker`). Both are UI classes, so checks run on the main actor;
/// `SpellingLayer` loads the words off the main thread and checks them in small batches.
@MainActor struct SystemSpellChecker {
    static let shared = SystemSpellChecker()
    #if os(iOS)
    private let checker = UITextChecker()
    private let language: String = {
        let available = UITextChecker.availableLanguages
        for preferred in Locale.preferredLanguages.map({ $0.replacingOccurrences(of: "-", with: "_") }) {
            if available.contains(preferred) { return preferred }
            let code = String(preferred.prefix { $0 != "_" })
            if let match = available.first(where: { $0 == code || $0.hasPrefix(code + "_") }) { return match }
        }
        return available.contains("en_US") ? "en_US" : available.first ?? "en_US"
    }()
    #endif
}

extension SystemSpellChecker: @MainActor SpellChecker {
    func check(_ word: String) -> [String]? {
        let range = NSRange(location: 0, length: (word as NSString).length)
        #if os(iOS)
        let miss = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language)
        guard miss.location != NSNotFound else { return nil }
        return checker.guesses(forWordRange: miss, in: word, language: language) ?? []
        #else
        let checker = NSSpellChecker.shared
        let miss = checker.checkSpelling(of: word, startingAt: 0, language: nil, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        guard miss.location != NSNotFound else { return nil }
        return checker.guesses(forWordRange: miss, in: word, language: nil, inSpellDocumentWithTag: 0) ?? []
        #endif
    }
}

/// The system checker with the notebook's per-word results (`EditorState.spellingCache`), so a re-run after an
/// index update only checks words it hasn't seen.
@MainActor struct CachedSpellChecker {
    let editor: EditorState
}

extension CachedSpellChecker: @MainActor SpellChecker {
    func check(_ word: String) -> [String]? {
        if let known = editor.spellingCache[word] { return known }
        let result = SystemSpellChecker.shared.check(word)
        editor.spellingCache[word] = .some(result)
        return result
    }
}

/// Red dotted lines under misspelled handwriting on one page, and the suggestions popover. Draws nothing and
/// checks nothing while spellcheck is off. Taps reach the words through the canvas (`EditorState.openSpelling`:
/// a drawing tap, or a finger tap while finger drawing is off); VoiceOver reaches them through each word's action.
/// Re-checks only when OCR (`search.revision`) or the settings change, never per stroke.
struct SpellingLayer: View {
    let page: PageInfo
    let editor: EditorState
    let session: AppSession
    let scale: CGFloat
    private var settings: LibrarySettings { session.library.settings }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if settings.spellcheck {
                ForEach(editor.misspellings[page.id] ?? [], id: \.self) { word in underline(word) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: "\(settings.spellcheck)-\(settings.userDictionary.hashValue)-\(session.shared.search.revision)") {
            await check()
        }
    }

    private func check() async {
        guard settings.spellcheck else { editor.misspellings[page.id] = nil; return }
        let words = await session.shared.search.handwriting(notebookID: editor.document.notebook.id, pageID: page.id)
        let dictionary = settings.userDictionary.union(editor.ignoredWords)
        let checker = CachedSpellChecker(editor: editor)
        var found: [Misspelling] = []
        // ponytail: main-actor checks in batches of 40 words, cached per word; fine for a page of handwriting, move
        // to a worker with NSSpellChecker on the Mac if pages with thousands of new OCR words appear.
        for start in stride(from: 0, to: words.count, by: 40) {
            found += HandwritingSpellcheck.misspellings(in: Array(words[start..<min(start + 40, words.count)]), checker: checker, userDictionary: dictionary)
            await Task.yield()
            if Task.isCancelled { return }
        }
        if editor.misspellings[page.id] != found { editor.misspellings[page.id] = found }
    }

    private func underline(_ word: Misspelling) -> some View {
        let zone = SpellingTarget.tapZone(word.rect)
        let target = SpellingTarget(pageID: page.id, word: word)
        let lineY = (word.rect.maxY + 3 - zone.minY) * scale
        return Canvas { context, size in
            var line = Path()
            line.move(to: CGPoint(x: 1, y: lineY))
            line.addLine(to: CGPoint(x: size.width - 1, y: lineY))
            context.stroke(line, with: .color(.red), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [0.1, 4.5]))
        }
        .frame(width: max(8, zone.width * scale), height: max(10, zone.height * scale))
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Misspelled word: \(word.word)")
        .accessibilityHint("Shows spelling suggestions")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("misspelling_\(word.word)")
        .accessibilityAction { editor.spelling = target }
        // Before `.position`, which fills the page: the arrow points at the word.
        .popover(isPresented: Binding(get: { editor.spelling == target }, set: { if !$0, editor.spelling == target { editor.spelling = nil } })) {
            SpellingPopover(word: word, ignore: { ignore(word) }, add: { add(word) })
                .presentationCompactAdaptation(.popover)
        }
        .position(x: zone.midX * scale, y: zone.midY * scale)
    }

    private func ignore(_ word: Misspelling) {
        editor.ignoredWords.insert(word.word)
        drop(word)
    }

    private func add(_ word: Misspelling) {
        do {
            try session.library.updateSettings { $0.userDictionary.insert(word.word) }
            drop(word)
        } catch { editor.errorMessage = "Couldn't add “\(word.word)” to your dictionary: \(error.localizedDescription)" }
    }

    /// Removes every underline of the same word on this page at once; the next check agrees.
    private func drop(_ word: Misspelling) {
        editor.spelling = nil
        let key = HandwritingSpellcheck.dictionaryKey(word.word)
        editor.misspellings[page.id]?.removeAll { HandwritingSpellcheck.dictionaryKey($0.word) == key }
    }
}

/// Goodnotes shows a suggestion to convert to; ink can't be rewritten, so a tapped suggestion is shown large to copy by hand.
private struct SpellingPopover: View {
    let word: Misspelling
    let ignore: () -> Void
    let add: () -> Void
    @State private var chosen: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("“\(word.word)” may be misspelled").mText(.headline)
            if word.suggestions.isEmpty {
                Text("No suggestions.").foregroundStyle(DS.token.textSecondary)
            } else {
                Text("Did you mean:").mText(.callout).foregroundStyle(DS.token.textSecondary)
                ViewThatFits(in: .horizontal) {
                    HStack { suggestions }
                    VStack(alignment: .leading) { suggestions }
                }
            }
            if let chosen {
                VStack(alignment: .leading, spacing: 4) {
                    Text(chosen).mText(.titleLarge).accessibilityIdentifier("spellingChosen")
                    Text("Ink can't be changed for you. Write it again this way if you like.")
                        .mText(.footnote).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            // Large text: stack the two buttons instead of clipping "Add to Dictionary".
            ViewThatFits(in: .horizontal) {
                HStack { ignoreButton; Spacer(); addButton }
                VStack(alignment: .leading, spacing: 10) { ignoreButton; addButton }
            }
        }
        .padding()
        .frame(minWidth: 280, idealWidth: 320, maxWidth: 400)
    }

    private var ignoreButton: some View {
        Button("Ignore", systemImage: "xmark", action: ignore).accessibilityIdentifier("spellingIgnore")
    }
    private var addButton: some View {
        Button("Add to Dictionary", systemImage: "book.closed", action: add).accessibilityIdentifier("spellingAddToDictionary")
    }

    private var suggestions: some View {
        ForEach(word.suggestions.prefix(4), id: \.self) { suggestion in
            Button(suggestion) { chosen = suggestion }
                .buttonStyle(.mSecondary)
                .accessibilityIdentifier("spellingSuggestion_\(suggestion)")
        }
    }
}
