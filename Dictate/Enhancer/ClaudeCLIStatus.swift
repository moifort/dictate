import Foundation
import Observation

/// What is known of the `claude` CLI: where it is, its version and whether
/// an account is signed in. Looked up on disk, then probed in the background.
@Observable
final class ClaudeCLIStatus {
    private(set) var path: URL?
    /// Version reported by `claude --version`: nil while probing or when the binary does not answer.
    private(set) var version: String?
    private(set) var isProbing = false
    /// Whether `claude auth status` reports a signed-in account; false until
    /// the first answer. Claude cannot review without one.
    private(set) var signedIn = false
    /// `claude auth login` is waiting for the user to approve in the browser.
    private(set) var isSigningIn = false

    /// Wraps every change of what is known: the app compares the automatic
    /// reviewer before and after, and refreshes what depends on it.
    @ObservationIgnored var onUpdate: (_ apply: () -> Void) -> Void = { $0() }

    @ObservationIgnored private let locator: ClaudeCLILocator
    @ObservationIgnored private let override: () -> String
    @ObservationIgnored private var probeTask: Task<Void, Never>?

    init(locator: ClaudeCLILocator = ClaudeCLILocator(), override: @escaping () -> String) {
        self.locator = locator
        self.override = override
        path = locator.locate(override: override())
    }

    /// The CLI is here and an account is signed in.
    var subscriptionReady: Bool { path != nil && signedIn }

    /// Where the CLI is right now, for the enhancer about to start it.
    func locate() -> URL? { locator.locate(override: override()) }

    /// Looks for the CLI again, and probes it when it moved.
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

    /// Asks the CLI again, e.g. after the user signed in to Claude.
    func recheck() {
        let before = path
        refresh()
        // A new path was already probed.
        if path == before { probe() }
    }

    /// Runs `claude auth login`, which opens the browser and waits for the
    /// user to approve, then asks the CLI again. No terminal needed: the
    /// browser hands the code back to the CLI itself.
    func signIn(timeout: Duration = .seconds(300)) {
        guard let path, !isSigningIn else { return }
        isSigningIn = true
        Log.app.info("claude sign-in started")
        ErrorReporter.breadcrumb("claude sign-in started", category: "enhancer")
        Task {
            do {
                let output = try await Subprocess.run(
                    path, ["auth", "login"], timeout: timeout, includingStandardError: true
                )
                Log.app.info("claude sign-in ended: status \(output.status), timed out \(output.timedOut)")
            } catch {
                ErrorReporter.capture(error, "claude auth login could not be run", category: "enhancer", level: .warning)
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
            async let version = ClaudeCLILocator.version(of: path)
            // A CLI too old to answer `auth status` keeps working as before once `--version` succeeds.
            async let signedIn = ClaudeCLILocator.isSignedIn(path)
            let (probedVersion, rawSignedIn) = await (version, signedIn)
            let probedSignedIn = probedVersion != nil ? (rawSignedIn ?? true) : (rawSignedIn ?? false)
            guard !Task.isCancelled else { return }
            Log.app.info("claude signed in: \(probedSignedIn)")
            onUpdate {
                self.version = probedVersion
                self.signedIn = probedSignedIn
                isProbing = false
            }
        }
    }

    /// Short form for the settings: the bundled copy hides deep inside the desktop app.
    func displayPath(_ url: URL) -> String {
        locator.displayPath(of: url)
    }

    /// For the error reports.
    var reportTag: String { path == nil ? "missing" : signedIn ? "signed_in" : "signed_out" }
}
