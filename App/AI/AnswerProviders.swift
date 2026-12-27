import Foundation
import MarginCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The model behind Ask AI. Only the on-device one exists: no cloud provider is built, so no note text can leave
/// the device whatever `cloudAllowed` says (docs/study-ai.md).
enum AIProviders {
    static var current: any AnswerProvider {
        #if DEBUG
        if FakeAnswerProvider.enabled { return FakeAnswerProvider() }
        #endif
        return OnDeviceAnswerProvider()
    }
}

/// Whether Apple's on-device model can run, in plain words for Settings and errors.
enum OnDeviceModel {
    enum Status: Equatable { case available, notSupported, appleIntelligenceOff, downloading, needsNewerSystem }

    static var status: Status {
        #if DEBUG
        if FakeAnswerProvider.enabled { return .available }
        #endif
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible): return .notSupported
            case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceOff
            case .unavailable(.modelNotReady): return .downloading
            case .unavailable: return .notSupported
            }
        }
        #endif
        return .needsNewerSystem
    }

    #if os(macOS)
    private static let systemName = "macOS"
    #else
    private static let systemName = "iPadOS or iOS"
    #endif

    static func message(_ status: Status) -> String {
        switch status {
        case .available: "Ready on this device."
        case .notSupported: "This device can't run Apple Intelligence, which AI features need."
        case .appleIntelligenceOff: "Turn on Apple Intelligence in the Settings app to use AI features."
        case .downloading: "Apple Intelligence is still downloading. Try again in a little while."
        case .needsNewerSystem: "AI features need \(systemName) 26 or later."
        }
    }
}

/// An error from the model, already in plain words.
struct AIProviderError: LocalizedError {
    let message: String
    /// The model's context window overflowed; Ask AI retries once with less text.
    var contextTooLong = false
    var errorDescription: String? { message }
}

/// Apple Foundation Models, on device. A new session per request: a session keeps its transcript, which would
/// fill the small context window and refuse a second request while one runs.
struct OnDeviceAnswerProvider: AnswerProvider {
    var isCloud: Bool { false }

    static let instructions = """
        You answer questions about the user's own notes. Use only the notes you are given. After each statement, \
        add the number of the note it comes from in square brackets, like [2]. Keep answers short and plain.
        """

    func answer(prompt: String, context: AIContext) async throws -> AIAnswer {
        let status = OnDeviceModel.status
        guard status == .available else { throw AIProviderError(message: OnDeviceModel.message(status)) }
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            do {
                let response = try await session.respond(to: prompt)
                try Task.checkCancellation()
                return AIAnswer.fromMarkers(response.content, context: context)
            } catch let error as LanguageModelSession.GenerationError {
                if case .exceededContextWindowSize = error { throw AIProviderError(message: Self.message(error), contextTooLong: true) }
                throw AIProviderError(message: Self.message(error))
            }
        }
        #endif
        throw AIProviderError(message: OnDeviceModel.message(.needsNewerSystem))
    }

    #if canImport(FoundationModels)
    @available(iOS 26, macOS 26, *)
    static func message(_ error: LanguageModelSession.GenerationError) -> String {
        switch error {
        case .exceededContextWindowSize: "There's too much text to read at once. Try a smaller part of your notes, like a selection."
        case .guardrailViolation, .refusal: "Apple Intelligence wouldn't answer this. Try asking another way."
        case .unsupportedLanguageOrLocale: "Apple Intelligence doesn't support this language yet."
        case .assetsUnavailable: OnDeviceModel.message(.downloading)
        case .rateLimited, .concurrentRequests: "Apple Intelligence is busy. Try again in a moment."
        default: "Apple Intelligence couldn't answer. Try again."
        }
    }
    #endif
}
