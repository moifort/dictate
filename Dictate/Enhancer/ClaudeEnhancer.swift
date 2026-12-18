import DictateKit

/// Routes a cloud reviewer's cleanups to its CLI (subscription) or HTTP API
/// (key), by the access picked in the settings.
final class ProviderEnhancer: WarmableEnhancer {
    private let access: () -> ProviderAccess
    private let cli: any WarmableEnhancer
    private let api: any Enhancer

    init(access: @escaping () -> ProviderAccess, cli: any WarmableEnhancer, api: any Enhancer) {
        self.access = access
        self.cli = cli
        self.api = api
    }

    /// Only the CLI may have a process to start ahead of time.
    func prewarm() {
        if access() == .subscription { cli.prewarm() }
    }

    func reset() {
        switch access() {
        case .subscription: cli.reset()
        case .apiKey: cli.shutdown()
        }
    }

    func shutdown() {
        cli.shutdown()
    }

    func enhance(_ transcription: Transcription, context: DictationContext) async throws -> String {
        switch access() {
        case .subscription: try await cli.enhance(transcription, context: context)
        case .apiKey: try await api.enhance(transcription, context: context)
        }
    }
}

typealias ClaudeEnhancer = ProviderEnhancer
