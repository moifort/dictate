import DictateKit
import Foundation

/// Turns a call's transcript into what an action asks, with Sonnet.
@MainActor
protocol MeetingWriting {
    func write(systemPrompt: String, transcript: String) async throws -> String
}

nonisolated enum MeetingWriterError: LocalizedError, Equatable {
    case timedOut

    var errorDescription: String? {
        String(localized: "Claude n'a pas répondu à temps.")
    }
}

/// Sonnet through the `claude` CLI and the user's subscription, one process
/// per job, or the Messages API and the user's key: the same access as for
/// dictation. The App Store build has the key only.
final class MeetingWriter: MeetingWriting {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// An hour of call is about 13k tokens in and a page out: Haiku's
    /// minutes miss owners and dates that Sonnet keeps.
    nonisolated static let model = "claude-sonnet-5-5"
    /// A long call's minutes take a minute or two; past this, something hangs.
    nonisolated static let timeout: Duration = .seconds(5 * 60)

    nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 330
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    private let access: () -> ClaudeAccess
    private let locate: () -> URL?
    private let apiKey: () -> String
    private let send: Send
    private let workingDirectory: URL

    init(
        access: @escaping () -> ClaudeAccess,
        locate: @escaping () -> URL?,
        apiKey: @escaping () -> String,
        send: @escaping Send = { try await MeetingWriter.session.data(for: $0) }
    ) {
        self.access = access
        self.locate = locate
        self.apiKey = apiKey
        self.send = send
        workingDirectory = FileManager.default.temporaryDirectory.appending(path: "Dictate", directoryHint: .isDirectory)
    }

    func write(systemPrompt: String, transcript: String) async throws -> String {
        let access = Distribution.isAppStore ? .apiKey : access()
        return try await Self.withTimeout(Self.timeout) { [self] in
            switch access {
            case .subscription: try await viaCLI(systemPrompt: systemPrompt, transcript: transcript)
            case .apiKey: try await viaAPI(systemPrompt: systemPrompt, transcript: transcript)
            }
        }
    }

    private func viaCLI(systemPrompt: String, transcript: String) async throws -> String {
        guard let executable = locate() else { throw ClaudeCLIError.notFound }
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let process = try ClaudeCLIProcess(
            executable: executable,
            arguments: ClaudeCLIEnhancer.arguments(model: Self.model, systemPrompt: systemPrompt),
            workingDirectory: workingDirectory
        )
        return try await process.send(transcript)
    }

    private func viaAPI(systemPrompt: String, transcript: String) async throws -> String {
        let key = apiKey().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw APIReviewError.missingKey(.anthropic) }
        let request = try Self.request(apiKey: key, systemPrompt: systemPrompt, transcript: transcript)
        let (data, response) = try await send(request)
        return try APIProvider.anthropic.text(from: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    nonisolated static func request(apiKey: String, systemPrompt: String, transcript: String) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "max_tokens": 8_192,
            "system": systemPrompt,
            "messages": [["role": "user", "content": transcript]],
        ])
        return request
    }

    /// The job, or `timedOut` once `limit` has passed; the job is cancelled.
    static func withTimeout(
        _ limit: Duration, _ job: @escaping () async throws -> String
    ) async throws -> String {
        let work = Task { try await job() }
        var expired = false
        let timer = Task {
            try await Task.sleep(for: limit)
            expired = true
            work.cancel()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            do {
                return try await work.value
            } catch {
                if expired { throw MeetingWriterError.timedOut }
                throw error
            }
        } onCancel: {
            work.cancel()
        }
    }
}
