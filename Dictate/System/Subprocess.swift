import Foundation

/// Runs a command line tool to completion, off the cooperative thread pool,
/// with a time limit: a tool that hangs is terminated, never waited on.
nonisolated enum Subprocess {
    struct Output: Sendable {
        let status: Int32
        /// Standard output, and standard error when asked for.
        let data: Data
        /// Terminated by the time limit.
        let timedOut: Bool

        var text: String { String(decoding: data, as: UTF8.self) }
        var succeeded: Bool { status == 0 && !timedOut }
    }

    /// Throws only when the tool cannot be launched. Standard input is empty:
    /// a tool waiting for it would otherwise wait for ever.
    static func run(
        _ executable: URL,
        _ arguments: [String],
        timeout: Duration = .seconds(30),
        includingStandardError: Bool = false,
        environment: [String: String]? = nil
    ) async throws -> Output {
        let process = Process()
        let output = Pipe()
        let collected = Collected()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = includingStandardError ? output : FileHandle.nullDevice
        // Read as it comes: a full pipe would block the tool before it exits.
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                collected.append(chunk)
            }
        }
        // DispatchWorkItem is thread-safe but not marked Sendable.
        nonisolated(unsafe) let timeoutWork = DispatchWorkItem {
            guard process.isRunning else { return }
            collected.markTimedOut()
            process.terminate()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { process in
                    timeoutWork.cancel()
                    output.fileHandleForReading.readabilityHandler = nil
                    // What is left in the pipe. Not after a timeout: a child the tool
                    // started may still hold the pipe open, and the read would wait for it.
                    if !collected.timedOut { collected.append(output.fileHandleForReading.readDataToEndOfFile()) }
                    continuation.resume(
                        returning: Output(
                            status: process.terminationStatus, data: collected.data, timedOut: collected.timedOut
                        ))
                }
                do {
                    try process.run()
                } catch {
                    timeoutWork.cancel()
                    output.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                    return
                }
                let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timeoutWork)
            }
        } onCancel: {
            timeoutWork.cancel()
            collected.markTimedOut()
            if process.isRunning { process.terminate() }
        }
    }

    /// Environment with `PATH` enriched so Node- and Homebrew-based CLIs
    /// launched from a GUI app can still resolve `#!/usr/bin/env node` and
    /// sibling binaries.
    static func toolEnvironment(
        for executable: URL? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        stripping removedKeys: Set<String> = [],
        adding extra: [String: String] = [:]
    ) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in removedKeys { env.removeValue(forKey: key) }
        var entries: [String] = []
        if let executable { entries.append(executable.deletingLastPathComponent().path) }
        entries.append(contentsOf: [
            home.appending(path: ".local/bin").path,
            home.appending(path: ".volta/bin").path,
            home.appending(path: ".bun/bin").path,
            home.appending(path: ".npm-global/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ])
        if let existing = env["PATH"], !existing.isEmpty {
            entries.append(contentsOf: existing.split(separator: ":").map(String.init))
        }
        var seen: Set<String> = []
        env["PATH"] = entries.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        for (key, value) in extra { env[key] = value }
        return env
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var expired = false

        func append(_ chunk: Data) { lock.withLock { buffer.append(chunk) } }
        func markTimedOut() { lock.withLock { expired = true } }
        var data: Data { lock.withLock { buffer } }
        var timedOut: Bool { lock.withLock { expired } }
    }
}
