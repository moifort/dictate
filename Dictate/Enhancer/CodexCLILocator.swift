import Foundation

/// Finds the `codex` CLI: explicit override, user installs, Homebrew, then
/// Node version managers (`nvm`, `volta`, `bun`, `npm`).
nonisolated struct CodexCLILocator: Sendable {
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    var systemDirectories: [URL] = [URL(filePath: "/opt/homebrew/bin"), URL(filePath: "/usr/local/bin")]

    func locate(override: String?) -> URL? {
        guard !Distribution.isAppStore else { return nil }
        if let override, !override.isEmpty {
            let candidate = URL(filePath: override)
            if isExecutable(candidate) { return candidate }
        }
        let candidates =
            [
                home.appending(path: ".local/bin/codex"),
                home.appending(path: ".volta/bin/codex"),
                home.appending(path: ".bun/bin/codex"),
                home.appending(path: ".npm-global/bin/codex"),
            ]
            + systemDirectories.map { $0.appending(path: "codex") }
        if let found = candidates.first(where: isExecutable) {
            return found
        }
        return newestNVMBinary(named: "codex")
    }

    /// Short form for the settings.
    func displayPath(of url: URL) -> String {
        let homePath = home.path
        return url.path.hasPrefix(homePath + "/") ? "~" + url.path.dropFirst(homePath.count) : url.path
    }

    /// Runs `codex --version`; nil when the binary does not answer like Codex CLI.
    static func version(of executable: URL, timeout: Duration = .seconds(5)) async -> String? {
        do {
            let output = try await Subprocess.run(
                executable, ["--version"], timeout: timeout,
                environment: Subprocess.toolEnvironment(for: executable)
            )
            return output.succeeded ? parseVersion(output.text) : nil
        } catch {
            ErrorReporter.capture(error, "codex --version could not be run", category: "enhancer", level: .warning)
            return nil
        }
    }

    /// Runs `codex login status`: whether a ChatGPT or OpenAI account is signed in.
    static func isSignedIn(_ executable: URL, timeout: Duration = .seconds(5)) async -> Bool? {
        do {
            let output = try await Subprocess.run(
                executable, ["login", "status"], timeout: timeout, includingStandardError: true,
                environment: Subprocess.toolEnvironment(for: executable)
            )
            return output.timedOut ? nil : parseSignedIn(output.text, succeeded: output.succeeded)
        } catch {
            ErrorReporter.capture(error, "codex login status could not be run", category: "enhancer", level: .warning)
            return nil
        }
    }

    /// `Logged in using ChatGPT` → `true`; `Not logged in` → `false`.
    static func parseSignedIn(_ output: String, succeeded: Bool) -> Bool? {
        let text = output.lowercased()
        if text.contains("not logged in") { return false }
        if text.contains("logged in") { return true }
        return succeeded ? true : nil
    }

    /// `codex-cli 0.177.4` → `0.177.4`.
    static func parseVersion(_ output: String) -> String? {
        for token in output.split(whereSeparator: \.isWhitespace) {
            let trimmed = token.hasPrefix("v") ? token.dropFirst() : token[...]
            if trimmed.first?.isNumber == true { return String(trimmed) }
        }
        return nil
    }

    private func newestNVMBinary(named name: String) -> URL? {
        let root = home.appending(path: ".nvm/versions/node")
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .map { (name: $0, version: Version($0.hasPrefix("v") ? String($0.dropFirst()) : $0)) }
            .sorted { $1.version < $0.version }
        for entry in versions {
            let candidate = root.appending(path: "\(entry.name)/bin/\(name)")
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }

    private func isExecutable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: url.path)
    }
}
