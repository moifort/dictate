import DictateKit
import Foundation
import FoundationModels

/// Why the on-device model cannot be used right now, in the user's words.
nonisolated enum AppleIntelligenceStatus: Equatable, Sendable {
    case available
    /// The Mac cannot run Apple Intelligence.
    case deviceNotEligible
    /// Off in System Settings.
    case notEnabled
    /// Being downloaded or not loaded yet.
    case modelNotReady
    case unavailable

    static var current: AppleIntelligenceStatus {
        switch SystemLanguageModel.default.availability {
        case .available: .available
        case .unavailable(.deviceNotEligible): .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled): .notEnabled
        case .unavailable(.modelNotReady): .modelNotReady
        case .unavailable: .unavailable
        }
    }

    var isAvailable: Bool { self == .available }

    /// Nil when available.
    var explanation: String? {
        switch self {
        case .available: nil
        case .deviceNotEligible: String(localized: "Ce Mac ne prend pas en charge Apple Intelligence.")
        case .notEnabled: String(localized: "Apple Intelligence est désactivé dans les Réglages Système.")
        case .modelNotReady: String(localized: "Le modèle d'Apple Intelligence se télécharge ou se prépare : réessayez dans un instant.")
        case .unavailable: String(localized: "Apple Intelligence est indisponible.")
        }
    }
}

nonisolated enum AppleIntelligenceError: LocalizedError, Equatable {
    case unavailable(AppleIntelligenceStatus)
    /// The model declined the text: its own content filters.
    case refused
    case tooLong

    var errorDescription: String? {
        switch self {
        case .unavailable(let status): status.explanation ?? String(localized: "Apple Intelligence est indisponible.")
        case .refused: String(localized: "Apple Intelligence a refusé ce texte.")
        case .tooLong: String(localized: "Dictée trop longue pour Apple Intelligence.")
        }
    }
}

/// Cleans up transcripts with the on-device model behind Apple Intelligence:
/// nothing leaves the Mac, no account needed.
///
/// Each dictation gets its own session, so none sees the previous ones, and
/// the next session is warmed up as soon as one is used. The model's context
/// is small (about 4 000 tokens), so the field's surroundings are kept short
/// and dropped altogether when the prompt still does not fit.
final class AppleIntelligenceEnhancer: Enhancer {
    /// Characters of text kept on each side of the cursor: half of what
    /// Claude gets, the prompt and the dictation need the rest of the window.
    static let contextLength = 250

    private let systemPrompt: () -> String
    private var warm: LanguageModelSession?
    private var isShutDown = false

    init(systemPrompt: @escaping () -> String) {
        self.systemPrompt = systemPrompt
    }

    static var status: AppleIntelligenceStatus { AppleIntelligenceStatus.current }

    /// Loads the model ahead of the next dictation, when it is available.
    func prewarm() {
        isShutDown = false
        guard warm == nil, Self.status.isAvailable else { return }
        let session = makeSession(.default)
        session.prewarm()
        warm = session
    }

    /// Replaces the waiting session, e.g. after the vocabulary changed.
    func reset() {
        warm = nil
        prewarm()
    }

    func shutdown() {
        isShutDown = true
        warm = nil
    }

    func enhance(_ transcription: Transcription, context: DictationContext) async throws -> String {
        isShutDown = false
        let status = Self.status
        guard status.isAvailable else { throw AppleIntelligenceError.unavailable(status) }
        let session = warm ?? makeSession(.default)
        warm = nil
        defer {
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown else { return }
                self.prewarm()
            }
        }
        return try await Self.retryingRefusal(of: transcription.text) { isRetry in
            guard isRetry else {
                return try await respondWithinWindow(session, guardrails: .default, to: context, transcription: transcription)
            }
            Log.dictation.notice("Apple Intelligence declined the text: asking again")
            ErrorReporter.breadcrumb("Apple Intelligence declined the text, asked again", category: "enhancer")
            let guardrails = SystemLanguageModel.Guardrails.permissiveContentTransformations
            return try await respondWithinWindow(makeSession(guardrails), guardrails: guardrails, to: context, transcription: transcription)
        }
    }

    /// Runs `attempt`, and once more when the model declined the text. The
    /// default filters judge what a dictation talks about; the second attempt
    /// uses the ones Apple gives to transform a text the user already wrote.
    ///
    /// With those a refusal comes back as the reply itself, which only
    /// `ReviewGuard` can catch: a dictation too short for it to judge is not
    /// tried again, or an apology would be pasted in its place.
    static func retryingRefusal(of transcript: String, _ attempt: (_ isRetry: Bool) async throws -> String) async throws -> String {
        do {
            return try await attempt(false)
        } catch AppleIntelligenceError.refused where WordErrorRate.words(in: transcript).count >= ReviewGuard.minimumJudgedWords {
            try Task.checkCancellation()
            return try await attempt(true)
        }
    }

    private func makeSession(_ guardrails: SystemLanguageModel.Guardrails) -> LanguageModelSession {
        LanguageModelSession(model: SystemLanguageModel(guardrails: guardrails), instructions: systemPrompt())
    }

    /// `guardrails` are those of `session`, for the one that replaces it.
    private func respondWithinWindow(
        _ session: LanguageModelSession, guardrails: SystemLanguageModel.Guardrails,
        to context: DictationContext, transcription: Transcription
    ) async throws -> String {
        do {
            return try await respond(session, to: Self.trimmed(context), transcription: transcription)
        } catch  where Self.exceedsContext(error) {
            // A long field: the dictation alone usually fits.
            var bare = context
            bare.precedingText = nil
            bare.followingText = nil
            do {
                return try await respond(makeSession(guardrails), to: bare, transcription: transcription)
            } catch  where Self.exceedsContext(error) {
                throw AppleIntelligenceError.tooLong
            }
        }
    }

    /// The prompt did not fit the model's window, in macOS 27's words or 26's.
    private static func exceedsContext(_ error: Error) -> Bool {
        if case LanguageModelError.contextSizeExceeded = error { return true }
        if case LanguageModelSession.GenerationError.exceededContextWindowSize = error { return true }
        return false
    }

    private func respond(
        _ session: LanguageModelSession, to context: DictationContext, transcription: Transcription
    ) async throws -> String {
        let message = PromptBuilder.userMessage(transcription: transcription, context: context)
        do {
            let response = try await session.respond(to: message, options: GenerationOptions(temperature: 0))
            try Task.checkCancellation()
            return PromptBuilder.extractReply(response.content)
        } catch let error as LanguageModelError {
            // macOS 27's errors.
            switch error {
            case .guardrailViolation, .refusal: throw AppleIntelligenceError.refused
            default: throw error
            }
        } catch let error as LanguageModelSession.GenerationError {
            // macOS 26's, deprecated since: kept while either may come.
            switch error {
            case .guardrailViolation, .refusal: throw AppleIntelligenceError.refused
            case .assetsUnavailable: throw AppleIntelligenceError.unavailable(.modelNotReady)
            default: throw error
            }
        }
    }

    /// The context cut down to what the small window can take.
    static func trimmed(_ context: DictationContext) -> DictationContext {
        var trimmed = context
        trimmed.precedingText = context.precedingText.map { $0.count > contextLength ? String($0.suffix(contextLength)) : $0 }
        trimmed.followingText = context.followingText.map { $0.count > contextLength ? String($0.prefix(contextLength)) : $0 }
        return trimmed
    }
}
