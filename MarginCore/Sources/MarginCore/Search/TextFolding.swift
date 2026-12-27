import Foundation

extension String {
    /// The text with case and accents removed: how the app compares names, queries and words.
    var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension StringProtocol {
    /// The runs of letters and digits.
    var words: [SubSequence] { split { !$0.isLetter && !$0.isNumber } }
}
