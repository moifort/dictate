import Darwin
import Foundation

/// Picks the fastest available model and lowest reasoning effort from Codex's
/// `model/list` response so dictation cleanup stays fast across account tiers
/// and model generations.
nonisolated enum CodexModelSelection {
    struct Pick: Equatable, Sendable {
        var model: String?
        var effort: String
    }

    private static let fastTokens = ["nano", "mini", "spark", "luna"]
    private static let effortOrder = ["none", "minimal", "low"]

    static func pick(from entries: [[String: Any]]) -> Pick {
        let visible = entries.filter { ($0["hidden"] as? Bool) != true }
        let pool = visible.isEmpty ? entries : visible
        let chosen =
            fastCandidate(in: pool)
            ?? pool.first(where: { ($0["isDefault"] as? Bool) == true })
            ?? pool.first
        guard let chosen else { return Pick(model: nil, effort: "low") }
        let model = (chosen["model"] as? String) ?? (chosen["id"] as? String)
        let effort = lowestEffort(in: chosen) ?? "low"
        return Pick(model: model, effort: effort)
    }

    private static func fastCandidate(in entries: [[String: Any]]) -> [String: Any]? {
        for token in fastTokens {
            if let match = entries.first(where: { entry in
                let id = ((entry["model"] as? String) ?? (entry["id"] as? String) ?? "").lowercased()
                return id.contains(token)
            }) {
                return match
            }
        }
        return entries.first { entry in
            let description = (entry["description"] as? String ?? "").lowercased()
            return description.contains("fast") && !description.contains("legacy")
        }
    }

    private static func lowestEffort(in entry: [String: Any]) -> String? {
        let supported = (entry["supportedReasoningEfforts"] as? [[String: Any]] ?? [])
            .compactMap { $0["reasoningEffort"] as? String }
        for preferred in effortOrder where supported.contains(preferred) {
            return preferred
        }
        return supported.first ?? (entry["defaultReasoningEffort"] as? String)
    }
}

/// One `codex app-server --stdio` process, started ahead of time and used for
/// a single ephemeral cleanup turn.
nonisolated final class CodexCLIProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let stderrBuffer = LockedSTDERR()
    private let workingDirectory: URL
    private let terminationLock = NSLock()
    private var terminated = false

    init(executable: URL, arguments: [String], workingDirectory: URL) throws {
        self.workingDirectory = workingDirectory
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = Subprocess.toolEnvironment(for: executable)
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

    /// Performs the JSON-RPC handshake, picks the fastest model available to
    /// the signed-in account, runs one ephemeral turn and returns the reply.
    @concurrent
    func send(systemPrompt: String, userMessage: String, model overrideModel: String? = nil) async throws -> String {
        defer { terminate() }
        try Task.checkCancellation()

        let outcome = OneShot<String>()
        let reader = Task.detached { [self] in
            do {
                let text = try await runSession(systemPrompt: systemPrompt, userMessage: userMessage, overrideModel: overrideModel)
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

    private func runSession(systemPrompt: String, userMessage: String, overrideModel: String?) async throws -> String {
        var iterator = output.fileHandleForReading.bytes.lines.makeAsyncIterator()

        try writeJSON([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": ["clientInfo": ["name": "dictate", "version": "1.0"]],
        ])
        _ = try await nextResponse(id: 1, from: &iterator)
        try writeJSON(["jsonrpc": "2.0", "method": "initialized", "params": [:]])

        let selection: CodexModelSelection.Pick
        if let overrideModel {
            selection = CodexModelSelection.Pick(model: overrideModel, effort: "low")
        } else {
            try writeJSON(["jsonrpc": "2.0", "id": 2, "method": "model/list", "params": [:]])
            let listResponse = try await nextResponse(id: 2, from: &iterator)
            let entries = (listResponse["result"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
            selection = CodexModelSelection.pick(from: entries)
        }

        var threadParams: [String: Any] = [
            "ephemeral": true,
            "approvalPolicy": "never",
            "sandbox": "read-only",
            "baseInstructions": systemPrompt,
            "developerInstructions": systemPrompt,
            "cwd": workingDirectory.path,
            "config": [
                "mcp_servers": [String: Any](),
                "web_search": "disabled",
            ],
        ]
        if let model = selection.model { threadParams["model"] = model }
        try writeJSON(["jsonrpc": "2.0", "id": 3, "method": "thread/start", "params": threadParams])
        let threadResponse = try await nextResponse(id: 3, from: &iterator)
        guard let threadID = ((threadResponse["result"] as? [String: Any])?["thread"] as? [String: Any])?["id"] as? String else {
            throw SubscriptionCLIError.noResult(.openAI, stderrBuffer.text)
        }

        try writeJSON([
            "jsonrpc": "2.0",
            "id": 4,
            "method": "turn/start",
            "params": [
                "threadId": threadID,
                "effort": selection.effort,
                "input": [["type": "text", "text": userMessage]],
            ],
        ])

        var reading = EventReading()
        while let line = try await iterator.next() {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let text = try reading.read(event) { return text }
        }
        throw SubscriptionCLIError.noResult(.openAI, stderrBuffer.text)
    }

    private func writeJSON(_ object: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: object)
        line.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: line)
    }

    private func nextResponse(
        id: Int,
        from iterator: inout AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator
    ) async throws -> [String: Any] {
        while let line = try await iterator.next() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            guard object["id"] as? Int == id else { continue }
            if let error = object["error"] as? [String: Any] {
                let message = (error["message"] as? String) ?? "JSON-RPC error"
                throw SubscriptionCLIError.failed(.openAI, message)
            }
            return object
        }
        throw SubscriptionCLIError.noResult(.openAI, stderrBuffer.text)
    }

    /// Interprets `codex app-server` JSON-RPC messages during an active turn.
    struct EventReading {
        mutating func read(_ event: [String: Any]) throws -> String? {
            if let error = event["error"] as? [String: Any] {
                let message = (error["message"] as? String) ?? "Codex error"
                throw SubscriptionCLIError.failed(.openAI, message)
            }
            guard let method = event["method"] as? String,
                let params = event["params"] as? [String: Any]
            else { return nil }

            switch method {
            case "item/completed":
                guard let item = params["item"] as? [String: Any],
                    item["type"] as? String == "agentMessage",
                    let text = item["text"] as? String, !text.isEmpty
                else { return nil }
                return text

            case "error":
                let error = params["error"] as? [String: Any]
                let willRetry = (params["willRetry"] as? Bool) ?? false
                let statusCode = Self.httpStatusCode(in: error)
                let message = Self.errorMessage(in: error)
                // Do not sit through 10 reconnection attempts when the user is
                // signed out or hit their usage limit: report immediately.
                if !willRetry || statusCode == 401 || statusCode == 403 || statusCode == 429 || Self.isFatalInfo(error) {
                    throw SubscriptionCLIError.failed(.openAI, message, statusCode: statusCode)
                }
                return nil

            case "turn/completed":
                let turn = params["turn"] as? [String: Any]
                if turn?["status"] as? String == "failed" {
                    let error = turn?["error"] as? [String: Any]
                    throw SubscriptionCLIError.failed(.openAI, Self.errorMessage(in: error), statusCode: Self.httpStatusCode(in: error))
                }
                if let items = turn?["items"] as? [[String: Any]] {
                    for item in items.reversed() where item["type"] as? String == "agentMessage" {
                        if let text = item["text"] as? String, !text.isEmpty { return text }
                    }
                }
                throw SubscriptionCLIError.noResult(.openAI, "")

            default:
                return nil
            }
        }

        private static func errorMessage(in error: [String: Any]?) -> String {
            let main = error?["message"] as? String ?? ""
            let details = error?["additionalDetails"] as? String ?? ""
            if !details.isEmpty && (main.isEmpty || main.lowercased().hasPrefix("reconnecting")) {
                return details
            }
            return main.isEmpty ? "Codex error" : main
        }

        private static func httpStatusCode(in error: [String: Any]?) -> Int? {
            guard let info = error?["codexErrorInfo"] as? [String: Any] else { return nil }
            for value in info.values {
                if let nested = value as? [String: Any], let code = nested["httpStatusCode"] as? Int {
                    return code
                }
            }
            return nil
        }

        private static func isFatalInfo(_ error: [String: Any]?) -> Bool {
            if let info = error?["codexErrorInfo"] as? String {
                let lower = info.lowercased()
                return lower.contains("unauthorized") || lower.contains("usagelimit")
            }
            if let info = error?["codexErrorInfo"] as? [String: Any] {
                return info.keys.contains { key in
                    let lower = key.lowercased()
                    return lower.contains("unauthorized") || lower.contains("usagelimit")
                }
            }
            return false
        }
    }
}

private nonisolated final class LockedSTDERR: @unchecked Sendable {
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
