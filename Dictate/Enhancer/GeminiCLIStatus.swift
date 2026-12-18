import AppKit
import Foundation
import Observation

/// What is known of the `gemini` CLI: where it is, its version and whether a
/// Google account is signed in.
@Observable
final class GeminiCLIStatus {
    private(set) var path: URL?
    private(set) var version: String?
    private(set) var isProbing = false
    private(set) var signedIn = false
    private(set) var isSigningIn = false

    @ObservationIgnored var onUpdate: (_ apply: () -> Void) -> Void = { $0() }

    @ObservationIgnored private let locator: GeminiCLILocator
    @ObservationIgnored private let override: () -> String
    @ObservationIgnored private var probeTask: Task<Void, Never>?

    init(locator: GeminiCLILocator = GeminiCLILocator(), override: @escaping () -> String) {
        self.locator = locator
        self.override = override
        path = locator.locate(override: override())
    }

    var subscriptionReady: Bool { path != nil && signedIn }

    func locate() -> URL? { locator.locate(override: override()) }

    func refresh() {
        let found = locate()
        guard found != path else { return }
        if found == nil {
            probeTask?.cancel()
            version = nil
            isProbing = false
            onUpdate {
                path = nil
                signedIn = false
            }
            return
        }
        onUpdate { path = found }
        probe()
    }

    func recheck() {
        let before = path
        refresh()
        if path == before { probe() }
    }

    /// Gemini CLI authenticates interactively on launch: open a small `.command`
    /// script in Terminal so the user can pick "Login with Google" without
    /// requiring Automation permissions.
    func signIn() {
        guard let path, !isSigningIn else { return }
        isSigningIn = true
        Log.app.info("gemini sign-in opened in Terminal")
        ErrorReporter.breadcrumb("gemini sign-in started", category: "enhancer")
        let directory = FileManager.default.temporaryDirectory.appending(path: "Dictate", directoryHint: .isDirectory)
        let script = directory.appending(path: "gemini-login.command")
        let quotedPath = "'" + path.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let binDir = "'" + path.deletingLastPathComponent().path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let contents = """
            #!/bin/sh
            export PATH=\(binDir):/opt/homebrew/bin:/usr/local/bin:"$PATH"
            exec \(quotedPath)
            """
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch {
            ErrorReporter.capture(error, "gemini sign-in script could not be opened", category: "enhancer", level: .warning)
        }
        isSigningIn = false
    }

    func probe() {
        probeTask?.cancel()
        version = nil
        guard let path else {
            isProbing = false
            onUpdate { signedIn = false }
            return
        }
        isProbing = true
        let locator = self.locator
        probeTask = Task {
            let probedVersion = await GeminiCLILocator.version(of: path)
            let probedSignedIn = probedVersion != nil && locator.isSignedIn()
            guard !Task.isCancelled else { return }
            Log.app.info("gemini signed in: \(probedSignedIn)")
            onUpdate {
                self.version = probedVersion
                self.signedIn = probedSignedIn
                isProbing = false
            }
        }
    }

    func displayPath(_ url: URL) -> String {
        locator.displayPath(of: url)
    }

    var reportTag: String { path == nil ? "missing" : signedIn ? "signed_in" : "signed_out" }
}
