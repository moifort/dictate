import DictateKit
import Foundation

/// Cleans up transcripts with Claude through the official `claude` CLI, so the
/// user's Claude subscription is used.
///
/// Starting the CLI takes seconds, so one process is started ahead of time
/// and waits for its single message. After each use a fresh process is
/// started, which keeps every cleanup independent of the previous ones. A
/// process left idle for `idleTimeout` is stopped rather than kept for ever:
/// the next press of the dictation key starts one again.
final class ClaudeCLIEnhancer: Enhancer {
    private let locate: () -> URL?
    private let systemPrompt: () -> String
    private let model: String
    private let idleTimeout: Duration
    private let workingDirectory: URL

    private var warm: ClaudeCLIProcess?
    private var idleStop: Task<Void, Never>?
    private var isShutDown = false

    /// Whether a process is waiting for the next dictation.
    var isWarm: Bool { warm?.isRunning == true }

    /// Haiku 4.5, pinned: the `haiku` alias now means Haiku 5.5, which thinks
    /// before answering whatever the CLI is told. On 60 real dictations
    /// (2026-10-28) 4.5 answered in 1.1 s median against 1.7 s, 1.5 s at p90
    /// against 3.0 s, and a blind review rated both equally.
    nonisolated static let defaultModel = "claude-haiku-4-5"

    init(
        locate: @escaping () -> URL?,
        systemPrompt: @escaping () -> String,
        model: String = ClaudeCLIEnhancer.defaultModel,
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

    static func arguments(model: String, systemPrompt: String) -> [String] {
        [
            "-p",
            "--model", model,
            "--tools", "",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--system-prompt", systemPrompt,
        ]
    }

    /// Makes sure a process is ready for the next dictation.
    func prewarm() {
        isShutDown = false
        guard warm?.isRunning != true else { return }
        warm?.terminate()
        warm = nil
        do {
            warm = try spawn()
        } catch ClaudeCLIError.notFound {
            // Expected on a Mac without Claude Code: the setup says so.
            warm = nil
        } catch {
            ErrorReporter.capture(error, "claude process could not be started ahead of time", category: "enhancer")
            warm = nil
        }
        if warm != nil {
            scheduleIdleStop()
        } else {
            idleStop?.cancel()
            idleStop = nil
        }
    }

    /// Replaces the waiting process, e.g. after the vocabulary or CLI path changed.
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
        let process: ClaudeCLIProcess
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
                // Spawn the next warm process after returning so pasting is not held back.
                Task { @MainActor [weak self] in
                    guard let self, !self.isShutDown else { return }
                    self.prewarm()
                }
            }
        }
        do {
            let reply = try await process.send(PromptBuilder.userMessage(transcription: transcription, context: context))
            return PromptBuilder.extractReply(reply)
        } catch {
            if ReviewFailure(error).lasts { shouldRewarm = false }
            throw error
        }
    }

    private func spawn() throws -> ClaudeCLIProcess {
        guard let executable = locate() else { throw ClaudeCLIError.notFound }
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        return try ClaudeCLIProcess(
            executable: executable,
            arguments: Self.arguments(model: model, systemPrompt: systemPrompt()),
            workingDirectory: workingDirectory
        )
    }

    /// A process idle for a long time is stopped: it would hold memory for
    /// nothing, and its session would go stale. `prewarm()` starts the next.
    private func scheduleIdleStop() {
        idleStop?.cancel()
        idleStop = Task { [weak self, idleTimeout] in
            try? await Task.sleep(for: idleTimeout)
            guard !Task.isCancelled, let self, self.warm != nil else { return }
            Log.dictation.info("claude process idle for \(idleTimeout): stopped until the next press")
            self.warm?.terminate()
            self.warm = nil
        }
    }
}
