import Foundation

/// Errors from a subscription CLI other than Claude (`codex`, `gemini`).
nonisolated enum SubscriptionCLIError: LocalizedError, Equatable {
    case notFound(Reviewer)
    /// The CLI returned an error, with an optional structured HTTP status or error code.
    case failed(Reviewer, String, statusCode: Int? = nil)
    case noResult(Reviewer, String)

    var reviewer: Reviewer {
        switch self {
        case .notFound(let reviewer), .failed(let reviewer, _, _), .noResult(let reviewer, _):
            reviewer
        }
    }

    var cliName: String {
        switch reviewer {
        case .openAI: "codex"
        case .gemini: "gemini"
        case .claude: "claude"
        case .none, .apple: reviewer.rawValue
        }
    }

    var errorDescription: String? {
        switch self {
        case .notFound(let reviewer):
            switch reviewer {
            case .openAI:
                String(localized: "CLI codex introuvable. Installez Codex CLI ou indiquez son chemin dans les réglages.")
            case .gemini:
                String(localized: "CLI gemini introuvable. Installez Gemini CLI ou indiquez son chemin dans les réglages.")
            default:
                String(localized: "CLI \(cliName) introuvable.")
            }
        case .failed(let reviewer, let message, _):
            String(localized: "\(reviewer.displayName) a renvoyé une erreur : \(message)")
        case .noResult(let reviewer, let details):
            if details.isEmpty {
                String(localized: "\(reviewer.displayName) s'est arrêté sans réponse.")
            } else {
                String(localized: "\(reviewer.displayName) s'est arrêté sans réponse. \(details)")
            }
        }
    }

    /// The CLI declined because the subscription's rate or usage limit is spent.
    var isUsageLimit: Bool {
        guard case .failed(_, let message, let statusCode) = self else { return false }
        if statusCode == 429 { return true }
        let text = message.lowercased()
        return text.contains("rate limit") || text.contains("usage limit") || text.contains("quota")
            || text.contains("resource_exhausted") || text.contains("too many requests")
            || text.contains("usage_limit")
    }

    /// The CLI is signed out or its OAuth session expired: every cleanup fails
    /// until the user signs in again.
    var isDisconnected: Bool {
        guard case .failed(_, let message, let statusCode) = self else { return false }
        if statusCode == 401 || statusCode == 403 { return true }
        let text = message.lowercased()
        return text.contains("unauthorized") || text.contains("not logged in") || text.contains("please login")
            || text.contains("codex login") || text.contains("sign in") || text.contains("authentication")
            || text.contains("oauth") || text.contains("invalid_grant") || text.contains("unauthenticated")
            || text.contains("credentials")
    }
}
