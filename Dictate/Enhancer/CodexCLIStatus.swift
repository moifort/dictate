import Foundation
import Observation

/// What is known of the `codex` CLI: where it is, its version and whether an
/// account is signed in. Looked up on disk, then probed in the background.
@Observable
final class CodexCLIStatus {
    private(set) var path: URL?
    private(set) var version: String?
    private(set) var isProbing = false
    private(set) var signedIn = false
    /// `codex login` is waiting for the user to approve in the browser.
    private(set) var isSigningIn = false

    @ObservationIgnored var onUpdate: (_ apply: () -> Void) -> Void = { $0() }

    @ObservationIgnored private let locator: CodexCLILocator
    @ObservationIgnored private let override: () -> String
    @ObservationIgnored private var probeTask: Task<Void, Never>?

    init(locator: CodexCLILocator = CodexCLILocator(), override: @escaping () -> String) {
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

    /// Runs `codex login`, which opens the browser and waits for the user to
    /// approve, then asks the CLI again.
    func signIn(timeout: Duration = .seconds(300)) {
        guard let path, !isSigningIn else { return }
        isSigningIn = true
        Log.app.info("codex sign-in started")
        ErrorReporter.breadcrumb("codex sign-in started", category: "enhancer")
        Task {
            do {
                let output = try await Subprocess.run(
                    path, ["login"], timeout: timeout, includingStandardError: true,
                    environment: Subprocess.toolEnvironment(for: path)
                )
                Log.app.info("codex sign-in ended: status \(output.status), timed out \(output.timedOut)")
            } catch {
                ErrorReporter.capture(error, "codex login could not be run", category: "enhancer", level: .warning)
            }
            isSigningIn = false
            probe()
        }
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
        probeTask = Task {
            async let version = CodexCLILocator.version(of: path)
            async let signedIn = CodexCLILocator.isSignedIn(path)
            let (probedVersion, rawSignedIn) = await (version, signedIn)
            let probedSignedIn = probedVersion != nil ? (rawSignedIn ?? false) : false
            guard !Task.isCancelled else { return }
            Log.app.info("codex signed in: \(probedSignedIn)")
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
