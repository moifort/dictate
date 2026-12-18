import SwiftUI

/// Opens one window at launch, for the App Store screenshots (Debug builds
/// only, nil otherwise):
///
///     Dictate.app/Contents/MacOS/Dictate -ScreenshotWindow settings -ScreenshotTab review
///
/// Windows: setup, permissions, stats, settings. Settings tabs: general, dictation,
/// lexicon, review. `-ScreenshotFlash claudeDisconnected` (or
/// `claudeDisconnectedRaw`, `unheard`) shows that indicator flash instead, and
/// `-ScreenshotReviewer apple` opens the delay chart on that model.
nonisolated enum ScreenshotMode {
    #if DEBUG
    static let window = UserDefaults.standard.string(forKey: "ScreenshotWindow").flatMap(WindowID.init(rawValue:))
    static let settingsTab = UserDefaults.standard.string(forKey: "ScreenshotTab").flatMap(SettingsTab.init(rawValue:))
    static let flash = UserDefaults.standard.string(forKey: "ScreenshotFlash")
    static let reviewer = UserDefaults.standard.string(forKey: "ScreenshotReviewer").flatMap(Reviewer.init(rawValue:))
    #else
    static let window: WindowID? = nil
    static let settingsTab: SettingsTab? = nil
    static let flash: String? = nil
    static let reviewer: Reviewer? = nil
    #endif
}

/// The Settings scene only opens from a view: the screenshot of the settings
/// goes through the statistics window, which steps aside once they are up.
struct ScreenshotSettingsOpener: ViewModifier {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content.task {
            guard ScreenshotMode.window == .settings else { return }
            openSettings()
            dismissWindow(.stats)
        }
    }
}
