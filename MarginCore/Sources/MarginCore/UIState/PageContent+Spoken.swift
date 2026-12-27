import Foundation

extension PageContent {
    /// What VoiceOver reads for a page: what is on it, then its typed text, recognised handwriting and PDF text (500 characters at most).
    public func spokenDescription(words pageWords: String, pdf: Bool) -> String {
        var ink = false, images = 0, texts: [String] = []
        for element in elements {
            switch element {
            case .stroke: ink = true
            case .text(let text): texts.append(text.text)
            case .image: images += 1
            }
        }
        var kinds: [String] = pdf ? ["PDF page"] : []
        if ink { kinds.append("Handwriting") }
        if !texts.isEmpty { kinds.append(texts.count == 1 ? "1 text box" : "\(texts.count) text boxes") }
        if images > 0 { kinds.append(images == 1 ? "1 image" : "\(images) images") }
        let words = (texts + [pageWords]).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = kinds.isEmpty ? "Empty page" : kinds.joined(separator: ", ")
        return words.isEmpty ? summary : "\(summary). \(words.prefix(500))"
    }
}
