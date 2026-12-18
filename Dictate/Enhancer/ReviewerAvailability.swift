/// Which reviewers can answer the next dictation, from what this Mac has.
/// A value, so the automatic choice can be tested without the app.
nonisolated struct ReviewerAvailability: Equatable, Sendable {
    /// The `claude` CLI is here and signed in.
    var claudeSubscriptionReady = false
    var claudeAccess: ProviderAccess = .subscription
    /// The `codex` CLI is here and signed in.
    var openAISubscriptionReady = false
    var openAIAccess: ProviderAccess = .subscription
    /// The `gemini` CLI is here and signed in.
    var geminiSubscriptionReady = false
    var geminiAccess: ProviderAccess = .subscription
    var savedKeys: Set<APIProvider> = []
    var appleIntelligence = false
    /// The cloud reviewers stay out of the App Store build.
    var appStore = Distribution.isAppStore

    /// Claude can review, through the access the user picked.
    var claudeReady: Bool {
        switch claudeAccess {
        case .subscription: claudeSubscriptionReady
        case .apiKey: savedKeys.contains(.anthropic)
        }
    }

    /// OpenAI can review, through the access the user picked.
    var openAIReady: Bool {
        switch openAIAccess {
        case .subscription: openAISubscriptionReady
        case .apiKey: savedKeys.contains(.openAI)
        }
    }

    /// Gemini can review, through the access the user picked.
    var geminiReady: Bool {
        switch geminiAccess {
        case .subscription: geminiSubscriptionReady
        case .apiKey: savedKeys.contains(.gemini)
        }
    }

    func isReady(_ reviewer: Reviewer) -> Bool {
        switch reviewer {
        case .none: true
        case .apple: appleIntelligence
        case .claude: claudeReady
        case .openAI: openAIReady
        case .gemini: geminiReady
        }
    }

    private static let priority: [Reviewer] = [.claude, .openAI, .gemini, .apple]

    /// Every reviewer that can answer now, in the order of preference.
    var detected: [Reviewer] {
        Self.priority.filter { (!$0.needsNetwork || !appStore) && isReady($0) }
    }

    /// Until the user picks, the first that can answer: Claude, then OpenAI,
    /// then Gemini (each through its subscription or saved key), then the
    /// on-device model, else the raw transcript.
    var automatic: Reviewer {
        Self.priority.first { (!$0.needsNetwork || !appStore) && isReady($0) } ?? .none
    }
}
