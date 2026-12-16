import Foundation
import Observation

/// The page in front: the app, its focused window's title and, when the
/// browser exposes it, the page's URL.
nonisolated struct FrontPage: Equatable, Sendable {
    var bundleID: String?
    var title: String?
    var url: URL?
}

/// Reads the page in front; nil when no browser is.
@MainActor protocol FrontPageReading: AnyObject {
    func frontPage() async -> FrontPage?
}

/// Recognizes a Google Meet call from the page in front.
nonisolated enum MeetCall {
    /// A meeting's code: three, four and three lowercase letters. Built per
    /// use: a `Regex` is not `Sendable`.
    private static var codePattern: Regex<(Substring, Substring)> { /\b([a-z]{3}-[a-z]{4}-[a-z]{3})\b/ }

    /// Chromium, WebKit and Gecko browsers, and the web apps Chrome installs.
    private static let browserPrefixes = [
        "com.google.Chrome", "com.apple.Safari", "company.thebrowser.", "com.microsoft.edgemac",
        "com.brave.Browser", "org.mozilla.firefox", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "org.chromium.Chromium",
    ]

    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return browserPrefixes.contains { bundleID.hasPrefix($0) }
    }

    /// The call's code, from the URL on meet.google.com, else from a title
    /// naming Meet; nil for anything else.
    static func code(in page: FrontPage) -> String? {
        guard isBrowser(page.bundleID) else { return nil }
        if let url = page.url, url.host(percentEncoded: false)?.lowercased() == "meet.google.com" {
            let path = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return path.wholeMatch(of: codePattern).map { String($0.1) }
        }
        guard let title = page.title, title.contains("Meet"), let match = title.firstMatch(of: codePattern) else { return nil }
        return String(match.1)
    }
}

/// Watches the page in front and offers to record a Meet call, once per
/// call: it never starts a recording on its own.
@Observable
final class MeetingDetector {
    /// The code of the call to offer recording, nil when there is none.
    private(set) var offer: String?

    @ObservationIgnored private let reader: FrontPageReading
    @ObservationIgnored private let isRecording: () -> Bool
    /// Calls offered and answered, accepted or not: never offered again.
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private var polling: Task<Void, Never>?

    /// Often enough to offer soon after joining, rarely enough to cost
    /// nothing: one accessibility read, only while a browser is in front.
    static let interval: Duration = .seconds(3)

    init(reader: FrontPageReading, isRecording: @escaping () -> Bool) {
        self.reader = reader
        self.isRecording = isRecording
    }

    func start() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
        offer = nil
    }

    /// One look at the page in front.
    func check() async {
        guard !isRecording() else { return set(nil) }
        let code = await reader.frontPage().flatMap(MeetCall.code(in:))
        guard !isRecording(), let code, !answered.contains(code) else { return set(nil) }
        set(code)
    }

    /// The user wants this call recorded: returns its code.
    @discardableResult
    func accept() -> String? {
        defer { answer() }
        return offer
    }

    func dismiss() {
        answer()
    }

    private func answer() {
        if let offer { answered.insert(offer) }
        set(nil)
    }

    private func set(_ code: String?) {
        if offer != code { offer = code }
    }
}
