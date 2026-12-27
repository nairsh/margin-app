import Foundation

/// The AI switches (M7, docs/study-ai.md). Both default to off: nothing is sent anywhere until the user turns AI on.
public struct AISettings: Codable, Hashable, Sendable {
    /// Master switch. Off = no AI entry point runs and the App shows no AI UI.
    public var aiEnabled = false
    /// Opt-in for providers that send note text off the device. Ignored while `aiEnabled` is off.
    public var cloudAllowed = false

    public init(aiEnabled: Bool = false, cloudAllowed: Bool = false) {
        self.aiEnabled = aiEnabled
        self.cloudAllowed = cloudAllowed
    }

    /// Missing keys read as off, so a partial or older file can never switch AI on.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aiEnabled = try c.decodeIfPresent(Bool.self, forKey: .aiEnabled) ?? false
        cloudAllowed = try c.decodeIfPresent(Bool.self, forKey: .cloudAllowed) ?? false
    }
}

/// Per-device preferences in `<library root>/settings.json`. Not synced: whether AI may run, or send notes to a
/// cloud model, is a choice made on each device.
public struct LibrarySettings: Codable, Hashable, Sendable {
    public var ai = AISettings()
    /// Words the spellchecker accepts (`HandwritingSpellcheck`). Compared ignoring case and accents.
    public var userDictionary: Set<String> = []
    /// Red dotted underlines under misspelled handwriting. Off by default: OCR misreads would show as mistakes.
    public var spellcheck = false

    public init(ai: AISettings = AISettings(), userDictionary: Set<String> = [], spellcheck: Bool = false) {
        self.ai = ai
        self.userDictionary = userDictionary
        self.spellcheck = spellcheck
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ai = try c.decodeIfPresent(AISettings.self, forKey: .ai) ?? AISettings()
        userDictionary = Set(try c.decodeIfPresent([String].self, forKey: .userDictionary) ?? [])
        spellcheck = try c.decodeIfPresent(Bool.self, forKey: .spellcheck) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ai, forKey: .ai)
        try c.encode(userDictionary.sorted(), forKey: .userDictionary)
        try c.encode(spellcheck, forKey: .spellcheck)
    }

    private enum CodingKeys: String, CodingKey { case ai, userDictionary, spellcheck }

    static let fileName = "settings.json"

    /// Defaults when the file is missing or unreadable (AI off). An unreadable file is left on disk until the next
    /// `updateSettings` replaces it.
    static func read(root: URL) -> LibrarySettings {
        let url = root.appending(path: fileName)
        guard let data = try? Layout.readIfExists(url), let s = try? JSONDecoder().decode(LibrarySettings.self, from: data) else {
            return LibrarySettings()
        }
        return s
    }

    func write(root: URL) throws {
        try sortedJSON(self).write(to: root.appending(path: Self.fileName), options: .atomic)
    }
}
