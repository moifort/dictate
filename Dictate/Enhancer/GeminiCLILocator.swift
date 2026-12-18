import Foundation

/// Finds the `gemini` CLI (`@google/gemini-cli`): explicit override, user
/// installs, Homebrew, then Node version managers (`nvm`, `volta`, `bun`, `npm`).
nonisolated struct GeminiCLILocator: Sendable {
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
                home.appending(path: ".local/bin/gemini"),
                home.appending(path: ".volta/bin/gemini"),
                home.appending(path: ".bun/bin/gemini"),
                home.appending(path: ".npm-global/bin/gemini"),
            ]
            + systemDirectories.map { $0.appending(path: "gemini") }
        if let found = candidates.first(where: isExecutable) {
            return found
        }
        return newestNVMBinary(named: "gemini")
    }

    func displayPath(of url: URL) -> String {
        let homePath = home.path
        return url.path.hasPrefix(homePath + "/") ? "~" + url.path.dropFirst(homePath.count) : url.path
    }

    /// Runs `gemini --version` with an enriched `PATH` so `#!/usr/bin/env node` resolves.
    static func version(of executable: URL, timeout: Duration = .seconds(5)) async -> String? {
        do {
            let output = try await Subprocess.run(
                executable, ["--version"], timeout: timeout,
                environment: Subprocess.toolEnvironment(for: executable)
            )
            return output.succeeded ? parseVersion(output.text) : nil
        } catch {
            ErrorReporter.capture(error, "gemini --version could not be run", category: "enhancer", level: .warning)
            return nil
        }
    }

    /// `0.25.0` or `gemini-cli 0.25.0` → `0.25.0`.
    static func parseVersion(_ output: String) -> String? {
        for token in output.split(whereSeparator: \.isWhitespace) {
            let trimmed = token.hasPrefix("v") ? token.dropFirst() : token[...]
            if trimmed.first?.isNumber == true { return String(trimmed) }
        }
        return nil
    }

    /// Gemini CLI has no `auth status` subcommand; it stores Google OAuth state
    /// under `~/.gemini/` in `oauth_creds.json` (tokens) and `google_accounts.json`
    /// (active account, also written when tokens live in the Keychain).
    func isSignedIn() -> Bool {
        let dir = home.appending(path: ".gemini", directoryHint: .isDirectory)
        if let data = try? Data(contentsOf: dir.appending(path: "oauth_creds.json")),
            Self.hasOAuthCredentials(data)
        {
            return true
        }
        if let data = try? Data(contentsOf: dir.appending(path: "google_accounts.json")),
            Self.hasActiveGoogleAccount(data)
        {
            return true
        }
        return false
    }

    static func hasOAuthCredentials(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let refresh = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let access = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !refresh.isEmpty || !access.isEmpty
    }

    static func hasActiveGoogleAccount(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let active = (json["active"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !active.isEmpty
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
