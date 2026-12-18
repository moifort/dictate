import Darwin
import DictateKit
import Foundation

/// Cleans up transcripts with Gemini through the official `gemini` CLI
/// (`@google/gemini-cli`), using the user's signed-in Google account.
final class GeminiCLIEnhancer: WarmableEnhancer {
    /// Gemini CLI's built-in alias for its fastest Flash-Lite model.
    nonisolated static let defaultModel = "flash-lite"

    private let locate: () -> URL?
    private let systemPrompt: () -> String
    private let model: String
    private let workingDirectory: URL

    init(
        locate: @escaping () -> URL?,
        systemPrompt: @escaping () -> String,
        model: String = GeminiCLIEnhancer.defaultModel
    ) {
        self.locate = locate
        self.systemPrompt = systemPrompt
        self.model = model
        workingDirectory = FileManager.default.temporaryDirectory.appending(path: "Dictate", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
    }

    func prewarm() {}
    func reset() {}
    func shutdown() {}

    static func arguments(model: String) -> [String] {
        ["-p", "", "--model", model, "--output-format", "stream-json", "-e", "none"]
    }

    func enhance(_ transcription: Transcription, context: DictationContext) async throws -> String {
        guard let executable = locate() else { throw SubscriptionCLIError.notFound(.gemini) }
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let promptFile = workingDirectory.appending(path: "gemini-system-\(UUID().uuidString).md")
        try Data(systemPrompt().utf8).write(to: promptFile)
        defer { try? FileManager.default.removeItem(at: promptFile) }

        let userMessage = PromptBuilder.userMessage(transcription: transcription, context: context)
        let process = try GeminiCLIProcess(
            executable: executable,
            arguments: Self.arguments(model: model),
            workingDirectory: workingDirectory,
            systemPromptFile: promptFile
        )
        let reply = try await process.send(userMessage)
        return PromptBuilder.extractReply(reply)
    }
}

/// One headless `gemini -p "" --output-format stream-json` invocation, reading
/// the dictation from stdin so user text never appears in process arguments.
nonisolated final class GeminiCLIProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let stderrBuffer = GeminiSTDERR()
    private let terminationLock = NSLock()
    private var terminated = false

    init(executable: URL, arguments: [String], workingDirectory: URL, systemPromptFile: URL) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        // Strip API key variables so Gemini CLI uses the user's signed-in Google
        // subscription rather than an unrelated key from the shell environment.
        process.environment = Subprocess.toolEnvironment(
            for: executable,
            stripping: ["GEMINI_API_KEY", "GOOGLE_API_KEY"],
            adding: ["GEMINI_SYSTEM_MD": systemPromptFile.path]
        )
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        errors.fileHandleForReading.readabilityHandler = { [stderrBuffer] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderrBuffer.append(chunk)
            }
        }
        do {
            try process.run()
        } catch {
            errors.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    deinit {
        terminate()
    }

    func terminate() {
        let shouldTerminate = terminationLock.withLock { () -> Bool in
            guard !terminated else { return false }
            terminated = true
            return true
        }
        guard shouldTerminate else { return }
        errors.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    @concurrent
    func send(_ content: String) async throws -> String {
        defer { terminate() }
        try Task.checkCancellation()
        try input.fileHandleForWriting.write(contentsOf: Data(content.utf8))
        try input.fileHandleForWriting.close()

        let outcome = OneShot<String>()
        let reader = Task.detached { [output, stderrBuffer] in
            do {
                let text = try await Self.readResult(from: output.fileHandleForReading, stderr: stderrBuffer)
                outcome.resolve(.success(text))
            } catch {
                outcome.resolve(.failure(error))
            }
        }
        defer { reader.cancel() }
        return try await withTaskCancellationHandler {
            try await outcome.value()
        } onCancel: {
            reader.cancel()
            terminate()
            outcome.resolve(.failure(CancellationError()))
        }
    }

    private static func readResult(from stdout: FileHandle, stderr: GeminiSTDERR) async throws -> String {
        var reading = StreamReading()
        for try await line in stdout.bytes.lines {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let outcome = try reading.read(event) { return outcome }
        }
        if let accumulated = reading.finalText { return accumulated }
        let details = stderr.text
        if !details.isEmpty {
            let candidate = SubscriptionCLIError.failed(.gemini, details)
            if candidate.isDisconnected || candidate.isUsageLimit { throw candidate }
        }
        throw SubscriptionCLIError.noResult(.gemini, details)
    }

    /// Parses Gemini CLI's `--output-format stream-json` NDJSON events.
    struct StreamReading {
        private var chunks: [String] = []

        var finalText: String? {
            let joined = chunks.joined()
            return joined.isEmpty ? nil : joined
        }

        mutating func read(_ event: [String: Any]) throws -> String? {
            guard let type = event["type"] as? String else { return nil }
            switch type {
            case "message":
                guard event["role"] as? String == "assistant",
                    let content = event["content"] as? String, !content.isEmpty
                else { return nil }
                if event["delta"] as? Bool == true {
                    chunks.append(content)
                } else {
                    chunks = [content]
                }
                return nil

            case "error":
                let message =
                    (event["message"] as? String)
                    ?? (event["error"] as? [String: Any])?["message"] as? String
                    ?? "Gemini CLI error"
                let code = (event["code"] as? Int) ?? (event["status"] as? Int)
                throw SubscriptionCLIError.failed(.gemini, message, statusCode: code)

            case "result":
                let status = event["status"] as? String ?? "success"
                if status != "success" {
                    let message =
                        ((event["error"] as? [String: Any])?["message"] as? String)
                        ?? (event["message"] as? String)
                        ?? status
                    throw SubscriptionCLIError.failed(.gemini, message)
                }
                if let response = event["response"] as? String, !response.isEmpty {
                    return response
                }
                if let text = finalText { return text }
                throw SubscriptionCLIError.noResult(.gemini, "")

            default:
                return nil
            }
        }
    }
}

private nonisolated final class GeminiSTDERR: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit = 4_096

    func append(_ chunk: Data) {
        lock.withLock {
            guard data.count < limit else { return }
            data.append(chunk.prefix(limit - data.count))
        }
    }

    var text: String {
        lock.withLock {
            String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
