import SwiftUI

@main
struct DictateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: appDelegate.model)
        } label: {
            Image(systemName: menuBarSymbol)
                .contentTransition(.symbolEffect(.replace))
                .animation(.snappy, value: appDelegate.model.controller.phase)
        }

        Settings {
            SettingsView(model: appDelegate.model)
        }

        Window("Configuration de Dictate", id: WindowID.setup.rawValue) {
            SetupView(model: appDelegate.model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(appDelegate.needsSetup || ScreenshotMode.window == .setup ? .presented : .suppressed)

        Window("Autorisations", id: WindowID.permissions.rawValue) {
            PermissionsView(model: appDelegate.model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(ScreenshotMode.window == .permissions ? .presented : .suppressed)

        Window("Statistiques", id: WindowID.stats.rawValue) {
            StatsView(history: appDelegate.model.history)
                .modifier(ScreenshotSettingsOpener())
        }
        .defaultSize(width: 560, height: 860)
        .defaultLaunchBehavior([.stats, .settings].contains(ScreenshotMode.window) ? .presented : .suppressed)

        #if !APP_STORE
        Window("Mise à jour", id: WindowID.update.rawValue) {
            UpdateView(updater: appDelegate.model.updater)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.suppressed)
        #endif
    }

    private var menuBarSymbol: String {
        switch appDelegate.model.controller.phase {
        case .idle: "mic"
        case .starting, .recording: "mic.fill"
        case .transcribing: "waveform"
        case .enhancing: "sparkles"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel

    override init() {
        // Before the model: its setup already touches the microphone and the models.
        ErrorReporter.start()
        // Before the settings are read: they may come from the other identifier.
        if !Self.isRunningTests, !UserDefaults.standard.bool(forKey: Self.migrationCheckedKey) {
            let migrated = IdentifierMigration().run()
            UserDefaults.standard.set(true, forKey: Self.migrationCheckedKey)
            if !migrated.isEmpty { Log.app.info("brought over: \(migrated.joined(separator: ", "), privacy: .public)") }
        }
        model = AppModel()
        super.init()
    }

    private static let migrationCheckedKey = "identifierMigrationCompleted"

    static let isRunningTests: Bool =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// The onboarding opens at every launch until dictation can work.
    var needsSetup: Bool {
        !Self.isRunningTests && model.setup.needsOnboarding
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        model.start()
        if needsSetup { NSApp.activate() }
        // Active, so the window is drawn as the front one.
        if ScreenshotMode.window != nil { NSApp.activate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }
}
