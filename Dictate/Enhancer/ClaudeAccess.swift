import Foundation

/// How Dictate reaches a cloud reviewer. The subscription is the default when
/// no key is saved: most users already pay for Claude, ChatGPT or Gemini, and
/// the CLI they signed in to costs nothing more.
nonisolated enum ProviderAccess: String, CaseIterable, Identifiable, Sendable {
    /// The provider's official CLI and the account signed in to it.
    case subscription
    /// The HTTP API, billed per token on the user's API key.
    case apiKey

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .subscription: String(localized: "Abonnement")
        case .apiKey: String(localized: "Clé API")
        }
    }
}

/// Kept as an alias so existing call sites and tests read naturally.
typealias ClaudeAccess = ProviderAccess
