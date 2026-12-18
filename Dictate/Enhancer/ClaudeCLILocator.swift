import Foundation

/// Finds the `claude` CLI: explicit override, then standalone installs, then
/// the newest copy bundled with the Claude desktop app.
nonisolated struct ClaudeCLILocator: Sendable {
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    var systemDirectories: [URL] = [URL(filePath: "/opt/homebrew/bin"), URL(filePath: "/usr/local/bin")]

    func locate(override: String?) -> URL? {
        guard !Distribution.isAppStore else { return nil }
        if let override, !override.isEmpty {
            let candidate = URL(filePath: override)
            if isExecutable(candidate) { return candidate }
        }
        let standalone =
            [home.appending(path: ".local/bin/claude"), home.appending(path: ".claude/local/claude")]
            + systemDirectories.map { $0.appending(path: "claude") }
        if let found = standalone.first(where: isExecutable) {
            return found
        }
        return newestBundledCLI()
    }

    /// `~/Library/Application Support/Claude/claude-code/<version>/<build>/claude.app/Contents/MacOS/claude`
    private func newestBundledCLI() -> URL? {
        let root = home.appending(path: "Library/Application Support/Claude/claude-code")
        let fileManager = FileManager.default
        let versions = ((try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [])
            .map { (name: $0, version: Version($0)) }
            .sorted { $1.version < $0.version }
        for entry in versions {
            let versionURL = root.appending(path: entry.name)
            let builds = ((try? fileManager.contentsOfDirectory(atPath: versionURL.path)) ?? []).sorted(by: >)
            for build in builds {
                let candidate = versionURL.appending(path: "\(build)/claude.app/Contents/MacOS/claude")
                if isExecutable(candidate) { return candidate }
            }
        }
        return nil
    }

    /// Short form for the settings: the bundled copy hides deep inside the desktop app.
    func displayPath(of url: URL) -> String {
        if url.path.contains("/Claude/claude-code/") { return String(localized: "App Claude") }
        let homePath = home.path
        return url.path.hasPrefix(homePath + "/") ? "~" + url.path.dropFirst(homePath.count) : url.path
    }

    /// Runs `claude --version`; nil when the binary does not answer like
    /// Claude Code, or not within `timeout`.
    static func version(of executable: URL, timeout: Duration = .seconds(5)) async -> String? {
        do {
            let output = try await Subprocess.run(executable, ["--version"], timeout: timeout)
            return output.succeeded ? parseVersion(output.text) : nil
        } catch {
            ErrorReporter.capture(error, "claude --version could not be run", category: "enhancer", level: .warning)
            return nil
        }
    }

    /// Runs `claude auth status`: whether an account is signed in, nil when the
    /// CLI does not answer in JSON (versions without the command) or hangs:
    /// an older CLI may take "auth status" for a prompt and wait.
    static func isSignedIn(_ executable: URL, timeout: Duration = .seconds(5)) async -> Bool? {
        do {
            let output = try await Subprocess.run(executable, ["auth", "status"], timeout: timeout)
            // Signed out exits non-zero but still answers in JSON.
            return output.timedOut ? nil : parseSignedIn(output.data)
        } catch {
            ErrorReporter.capture(error, "claude auth status could not be run", category: "enhancer", level: .warning)
            return nil
        }
    }

    /// `{"loggedIn": true, …}` → `true`.
    static func parseSignedIn(_ output: Data) -> Bool? {
        struct Status: Decodable { let loggedIn: Bool }
        return (try? JSONDecoder().decode(Status.self, from: output))?.loggedIn
    }

    /// `2.1.3 (Claude Code)` → `2.1.3`.
    static func parseVersion(_ output: String) -> String? {
        guard let first = output.split(whereSeparator: \.isWhitespace).first, first.first?.isNumber == true else {
            return nil
        }
        return String(first)
    }

    private func isExecutable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: url.path)
    }
}
