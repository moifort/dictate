import Darwin
import Foundation

nonisolated enum ClaudeCLIError: LocalizedError, Equatable {
    case notFound
    /// The CLI's `result` text, and the `error` code of the reply it made up
    /// itself when the API or the sign-in failed (see `ErrorCode`).
    case failed(String, code: String? = nil)
    case noResult(String)

    /// The codes the CLI puts in the `error` field of the assistant message
    /// it makes up on a failure, as its SDK documents them. Stable, unlike
    /// the wording of the text, which is only the fallback for older CLIs.
    enum ErrorCode {
        static let authenticationFailed = "authentication_failed"
        static let rateLimit = "rate_limit"
        static let billingError = "billing_error"
    }

    var errorDescription: String? {
        switch self {
        case .notFound:
            String(localized: "CLI claude introuvable. Installez Claude Code ou indiquez son chemin dans les réglages.")
        case .failed(let message, _):
            String(localized: "Claude a renvoyé une erreur : \(message)")
        case .noResult(let details):
            String(localized: "Claude Code s'est arrêté sans réponse. \(details)")
        }
    }

    /// Claude declining because the subscription's session, weekly or spend
    /// limit is spent. The CLI says so in its `result` text ("You've hit your
    /// session limit · resets 3:20pm", "Usage limit reached"…); nothing in
    /// Dictate caused it and the raw transcript goes in. Any other wording
    /// stays a failure to look into.
    var isUsageLimit: Bool {
        guard case .failed(let message, let code) = self else { return false }
        if let code { return code == ErrorCode.rateLimit || code == ErrorCode.billingError }
        let text = message.lowercased()
        if text.contains("usage limit") { return true }
        return text.contains("limit") && (text.contains("hit your") || text.contains("reached your"))
    }

    /// The CLI is signed out or its OAuth session expired ("Failed to
    /// authenticate: OAuth session expired…", "Please run /login"): every
    /// cleanup fails until the user signs in again, so it must show.
    var isDisconnected: Bool {
        guard case .failed(let message, let code) = self else { return false }
        if let code { return code == ErrorCode.authenticationFailed }
        let text = message.lowercased()
        return text.contains("/login") || text.contains("failed to authenticate") || text.contains("oauth")
    }
}

/// One `claude -p` process in stream-json mode, started ahead of time and
/// used for exactly one message.
nonisolated final class ClaudeCLIProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let stderrBuffer = LockedBuffer()
    private let terminationLock = NSLock()
    private var terminated = false

    init(executable: URL, arguments: [String], workingDirectory: URL) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        // Cleaning up a transcript needs no extended thinking; with thinking on,
        // a cold Haiku request was measured at 4.6 s instead of 1.5 s. CLI
        // 2.1.293 with Haiku 5.5 thinks anyway (~250 tokens, ~1 s): neither
        // this, CLAUDE_CODE_DISABLE_THINKING, alwaysThinkingEnabled nor
        // --effort low turned it off on 2026-10-11, hence Haiku 4.5, which
        // does not think (ClaudeCLIEnhancer.defaultModel).
        var environment = ProcessInfo.processInfo.environment
        environment["MAX_THINKING_TOKENS"] = "0"
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // Writing to a process that already exited must throw EPIPE, not kill the app with SIGPIPE.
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

    var isRunning: Bool { process.isRunning }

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

    /// Sends one user message and returns the `result` text.
    @concurrent
    func send(_ content: String) async throws -> String {
        defer { terminate() }
        try Task.checkCancellation()
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: line)
        try input.fileHandleForWriting.close()

        let outcome = OneShot<String>()
        let reader = Task.detached { [output, stderrBuffer] in
            do {
                outcome.resolve(.success(try await Self.readResult(from: output.fileHandleForReading, stderr: stderrBuffer)))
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

    /// Returns on the assistant's text rather than on the `result` event: the
    /// CLI writes a post-turn summary before `result`, measured at 2.5 to 5 s
    /// on 2026-10-11 with CLI 2.1.293, longer than the cleanup itself.
    private static func readResult(from stdout: FileHandle, stderr: LockedBuffer) async throws -> String {
        var reading = StreamReading()
        for try await line in stdout.bytes.lines {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let outcome = try reading.read(event) { return outcome }
        }
        throw ClaudeCLIError.noResult(stderr.text)
    }

    /// What the CLI's stream-json events amount to, one event at a time.
    struct StreamReading {
        /// The `error` code of a reply the CLI made up, kept for the `result` event.
        private var errorCode: String?

        /// The cleanup once known, nil while it is not, or the failure.
        mutating func read(_ event: [String: Any]) throws -> String? {
            if event["type"] as? String == "assistant", let code = event["error"] as? String { errorCode = code }
            if let text = ClaudeCLIProcess.assistantText(event) { return text }
            guard event["type"] as? String == "result" else { return nil }
            let text = event["result"] as? String ?? ""
            let subtype = event["subtype"] as? String ?? "unknown"
            if event["is_error"] as? Bool == true || subtype != "success" {
                throw ClaudeCLIError.failed(text.isEmpty ? subtype : text, code: errorCode)
            }
            return text
        }
    }

    /// The text of a model reply. Nil for thinking-only messages and for the
    /// messages the CLI makes up itself on an API or login error, which carry
    /// an `error` field: those are left for the `result` event to report.
    static func assistantText(_ event: [String: Any]) -> String? {
        guard event["type"] as? String == "assistant", event["error"] == nil,
            let message = event["message"] as? [String: Any],
            message["model"] as? String != "<synthetic>",
            let content = message["content"] as? [[String: Any]]
        else { return nil }
        let joined = content.compactMap { ($0["type"] as? String == "text") ? $0["text"] as? String : nil }.joined()
        return joined.isEmpty ? nil : joined
    }
}

/// Resolves a single async result exactly once, from any thread.
nonisolated final class OneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var continuation: CheckedContinuation<Value, Error>?

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func resolve(_ newResult: Result<Value, Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = newResult
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: newResult)
    }
}

private nonisolated final class LockedBuffer: @unchecked Sendable {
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
