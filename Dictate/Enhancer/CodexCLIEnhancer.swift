import DictateKit
import Foundation

/// Cleans up transcripts with OpenAI through the official `codex` CLI, so the
/// user's ChatGPT subscription is used.
///
/// Keeps one warm `codex app-server --stdio` process ready ahead of time and
/// uses it for a single ephemeral turn before spawning the next warm process.
final class CodexCLIEnhancer: WarmableEnhancer {
    private let locate: () -> URL?
    private let systemPrompt: () -> String
    private let model: String?
    private let idleTimeout: Duration
    private let workingDirectory: URL

    private var warm: CodexCLIProcess?
    private var idleStop: Task<Void, Never>?
    private var isShutDown = false

    var isWarm: Bool { warm?.isRunning == true }

    init(
        locate: @escaping () -> URL?,
        systemPrompt: @escaping () -> String,
        model: String? = nil,
        idleTimeout: Duration = .seconds(15 * 60)
    ) {
        self.locate = locate
        self.systemPrompt = systemPrompt
        self.model = model
        self.idleTimeout = idleTimeout
        workingDirectory = FileManager.default.temporaryDirectory.appending(path: "Dictate", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
    }

    deinit {
        idleStop?.cancel()
        warm?.terminate()
    }

    static var arguments: [String] {
        ["app-server", "--stdio", "-c", "approval_policy=\"never\""]
    }

    func prewarm() {
        isShutDown = false
        guard warm?.isRunning != true else { return }
        warm?.terminate()
        warm = nil
        do {
            warm = try spawn()
        } catch SubscriptionCLIError.notFound {
            warm = nil
        } catch {
            ErrorReporter.capture(error, "codex process could not be started ahead of time", category: "enhancer")
            warm = nil
        }
        if warm != nil {
            scheduleIdleStop()
        } else {
            idleStop?.cancel()
            idleStop = nil
        }
    }

    func reset() {
        warm?.terminate()
        warm = nil
        prewarm()
    }

    func shutdown() {
        isShutDown = true
        idleStop?.cancel()
        idleStop = nil
        warm?.terminate()
        warm = nil
    }

    func enhance(_ transcription: Transcription, context: DictationContext) async throws -> String {
        isShutDown = false
        let process: CodexCLIProcess
        if let warm, warm.isRunning {
            process = warm
            self.warm = nil
        } else {
            warm?.terminate()
            warm = nil
            process = try spawn()
        }
        var shouldRewarm = true
        defer {
            if shouldRewarm {
                Task { @MainActor [weak self] in
                    guard let self, !self.isShutDown else { return }
                    self.prewarm()
                }
            }
        }
        do {
            let reply = try await process.send(
                systemPrompt: systemPrompt(),
                userMessage: PromptBuilder.userMessage(transcription: transcription, context: context),
                model: model
            )
            return PromptBuilder.extractReply(reply)
        } catch {
            if ReviewFailure(error).lasts { shouldRewarm = false }
            throw error
        }
    }

    private func spawn() throws -> CodexCLIProcess {
        guard let executable = locate() else { throw SubscriptionCLIError.notFound(.openAI) }
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        return try CodexCLIProcess(
            executable: executable,
            arguments: Self.arguments,
            workingDirectory: workingDirectory
        )
    }

    private func scheduleIdleStop() {
        idleStop?.cancel()
        idleStop = Task { @MainActor [weak self, idleTimeout] in
            try? await Task.sleep(for: idleTimeout)
            guard !Task.isCancelled, let self else { return }
            self.warm?.terminate()
            self.warm = nil
        }
    }
}
