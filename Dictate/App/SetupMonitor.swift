import Foundation

/// Refreshes the onboarding checklist at the pace it asks for
/// (`SetupChecklist.pollInterval`), since macOS does not notify permission
/// changes, and stops once everything is ready.
final class SetupMonitor {
    private let refresh: () -> SetupChecklist
    private var timer: Timer?

    /// `refresh` reads the system again and returns the new checklist.
    init(refresh: @escaping () -> SetupChecklist) {
        self.refresh = refresh
    }

    isolated deinit {
        timer?.invalidate()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Starts, adjusts or stops the polling for `checklist`.
    func follow(_ checklist: SetupChecklist) {
        let interval = checklist.pollInterval
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = nil
        guard let interval else {
            Log.app.info("setup complete")
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                self.follow(self.refresh())
            }
        }
    }
}
