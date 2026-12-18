import DictateKit
import Foundation

nonisolated enum SelectedEnhancerError: LocalizedError {
    case noReviewer

    var errorDescription: String? { String(localized: "Aucun relecteur choisi.") }
}

/// An enhancer that keeps something ready between dictations.
protocol WarmableEnhancer: Enhancer {
    func prewarm()
    func reset()
    func shutdown()
}

extension ClaudeCLIEnhancer: WarmableEnhancer {}
extension AppleIntelligenceEnhancer: WarmableEnhancer {}

/// Routes each dictation to the reviewer picked in the settings. Every
/// enhancer stays around: switching is instant and nothing is reloaded.
///
/// The cloud reviewers need the network: without it, or when one fails, the
/// on-device model steps in when this Mac has it, so dictation keeps
/// working offline without the user touching anything.
final class SelectedEnhancer: WarmableEnhancer {
    private let reviewer: () -> Reviewer
    private let isOnline: () -> Bool
    private let appleAvailable: () -> Bool
    private let apple: any WarmableEnhancer
    private let claude: any WarmableEnhancer
    /// OpenAI and Gemini, through the user's keys: nothing to keep warm.
    private let others: [Reviewer: any Enhancer]
    /// The reviewers whose last cleanup failed in a way that lasts: signed
    /// out, key refused, limit reached. Every dictation then goes to the
    /// fallback or in raw until the reviewer answers again: the indicator
    /// and the menu say so.
    private var problems: [Reviewer: ReviewFailure] = [:]

    init(
        reviewer: @escaping () -> Reviewer,
        isOnline: @escaping () -> Bool = { true },
        appleAvailable: @escaping () -> Bool = { AppleIntelligenceEnhancer.status.isAvailable },
        apple: any WarmableEnhancer,
        claude: any WarmableEnhancer,
        others: [Reviewer: any Enhancer] = [:]
    ) {
        self.reviewer = reviewer
        self.isOnline = isOnline
        self.appleAvailable = appleAvailable
        self.apple = apple
        self.claude = claude
        self.others = others
    }

    var plannedReviewer: Reviewer? { effectiveReviewer }

    /// The reviewer the next dictation will actually go to.
    var effectiveReviewer: Reviewer {
        let chosen = reviewer()
        return chosen.needsNetwork && !isOnline() && appleAvailable() ? .apple : chosen
    }

    /// Only the reviewer about to be used is warmed up: a CLI process costs
    /// seconds to start and the on-device model takes memory.
    func prewarm() {
        switch effectiveReviewer {
        case .apple: apple.prewarm()
        case .claude: claude.prewarm()
        case .openAI, .gemini:
            (others[effectiveReviewer] as? any WarmableEnhancer)?.prewarm()
        case .none: break
        }
    }

    /// The prompt or the choice changed: drop what is waiting and warm up the right one.
    func reset() {
        let active = effectiveReviewer
        switch active {
        case .apple:
            claude.shutdown()
            shutdownOthers()
            apple.reset()
        case .claude:
            apple.shutdown()
            shutdownOthers()
            claude.reset()
        case .openAI, .gemini:
            apple.shutdown()
            claude.shutdown()
            shutdownOthers(except: active)
            (others[active] as? any WarmableEnhancer)?.reset()
        case .none:
            apple.shutdown()
            claude.shutdown()
            shutdownOthers()
        }
    }

    func shutdown() {
        apple.shutdown()
        claude.shutdown()
        shutdownOthers()
    }

    private func shutdownOthers(except active: Reviewer? = nil) {
        for (reviewer, enhancer) in others where reviewer != active {
            (enhancer as? any WarmableEnhancer)?.shutdown()
        }
    }

    /// The lasting problem of `reviewer`'s last cleanup, nil once it answered.
    func problem(of reviewer: Reviewer) -> ReviewFailure? { problems[reviewer] }

    /// Forgets `reviewer`'s problem once fixed outside a dictation, e.g. signed in again.
    func forgetProblem(of reviewer: Reviewer) { problems[reviewer] = nil }

    func enhance(_ transcription: Transcription, context: DictationContext) async throws -> String {
        try await review(transcription, context: context).text
    }

    func review(_ transcription: Transcription, context: DictationContext) async throws -> Review {
        let configured = reviewer()
        let chosen = configured.needsNetwork && !isOnline() && appleAvailable() ? .apple : configured
        switch chosen {
        case .none:
            throw SelectedEnhancerError.noReviewer
        case .apple:
            if configured != .apple {
                Log.dictation.info("offline: Apple Intelligence reviews instead of \(configured.rawValue, privacy: .public)")
            }
            return try await ask(.apple, apple, transcription, context)
        case .claude, .openAI, .gemini:
            guard let remote = chosen == .claude ? claude : others[chosen] else {
                throw SelectedEnhancerError.noReviewer
            }
            do {
                return try await ask(chosen, remote, transcription, context)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                guard !Task.isCancelled, appleAvailable() else { throw error }
                let name = chosen.rawValue
                switch ReviewFailure(error) {
                case .rateLimited:
                    // The limit is spent until it resets: not a failure to look into.
                    Log.dictation.notice("\(name, privacy: .public) usage limit reached, Apple Intelligence reviews instead")
                    ErrorReporter.breadcrumb("\(name) usage limit reached, falling back to Apple Intelligence", category: "enhancer")
                case .disconnected:
                    // Only the user can sign in again or fix the key: the indicator or the menu tells them.
                    Log.dictation.notice("\(name, privacy: .public) signed out or key refused, Apple Intelligence reviews instead")
                    ErrorReporter.breadcrumb("\(name) signed out or key refused, falling back to Apple Intelligence", category: "enhancer")
                case .timedOut, .diverged, .other:
                    Log.dictation.error("\(name, privacy: .public) failed, Apple Intelligence reviews instead: \(error.localizedDescription, privacy: .public)")
                    ErrorReporter.capture(error, "\(name) failed, falling back to Apple Intelligence", category: "enhancer", level: .warning)
                }
                return Review(text: try await apple.enhance(transcription, context: context), reviewer: .apple)
            }
        }
    }

    /// One reviewer's cleanup, remembering a lasting problem until it answers again.
    private func ask(
        _ reviewer: Reviewer, _ enhancer: any Enhancer, _ transcription: Transcription, _ context: DictationContext
    ) async throws -> Review {
        do {
            let text = try await enhancer.enhance(transcription, context: context)
            problems[reviewer] = nil
            return Review(text: text, reviewer: reviewer)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            let failure = ReviewFailure(error)
            if failure.lasts { problems[reviewer] = failure }
            throw error
        }
    }
}
