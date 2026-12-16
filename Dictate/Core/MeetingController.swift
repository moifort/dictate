import DictateKit
import Foundation
import Observation

/// What the meeting controller records with: `MeetingRecorder`, or a fake in tests.
@MainActor protocol MeetingCapturing: AnyObject {
    func start(in folder: URL) async throws
    func stop() -> MeetingRecording?
}

extension MeetingRecorder: MeetingCapturing {}

enum MeetingPhase: Equatable {
    case idle
    /// The microphone and the tap are opening.
    case starting
    case recording(since: Date)
}

/// Records a call, both sides, from a menu item or the pill's stop button.
/// Dictation pauses meanwhile: `DictationController` asks `isActive`.
@Observable
final class MeetingController {
    private(set) var phase: MeetingPhase = .idle
    /// Why the last start failed, for the menu; nil once one succeeds.
    private(set) var lastError: String?
    private(set) var lastRecording: MeetingRecording?
    /// Once per finished recording, with its files.
    @ObservationIgnored var onFinished: ((MeetingRecording) -> Void)?

    @ObservationIgnored private let recorder: MeetingCapturing
    @ObservationIgnored private let folder: () -> URL
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// A stop that came while the sources were still opening.
    @ObservationIgnored private var stopRequested = false

    init(
        recorder: MeetingCapturing,
        folder: @escaping () -> URL = { MeetingController.folder(in: AppPaths().meetings, startingAt: .now) },
        now: @escaping () -> Date = Date.init
    ) {
        self.recorder = recorder
        self.folder = folder
        self.now = now
    }

    var isActive: Bool { phase != .idle }

    func start() {
        guard phase == .idle else { return }
        phase = .starting
        stopRequested = false
        let folder = folder()
        starting = Task {
            do {
                try await recorder.start(in: folder)
            } catch {
                Log.meeting.error("meeting recording could not start: \(error.localizedDescription, privacy: .public)")
                ErrorReporter.capture(error, "meeting recording could not start", category: "meeting")
                lastError = error.localizedDescription
                phase = .idle
                return
            }
            lastError = nil
            phase = .recording(since: now())
            Log.meeting.info("meeting recording started")
            if stopRequested { stop() }
        }
    }

    func stop() {
        switch phase {
        case .idle:
            return
        case .starting:
            stopRequested = true
        case .recording:
            phase = .idle
            guard let recording = recorder.stop() else { return }
            lastRecording = recording
            Log.meeting.info("meeting recording stopped after \(recording.duration.components.seconds) s")
            onFinished?(recording)
        }
    }

    /// Waits for the sources to open, or to fail, after `start()`.
    func waitUntilStarted() async {
        await starting?.value
    }

    /// One folder per call, named after its start in local time.
    nonisolated static func folder(in base: URL, startingAt date: Date, timeZone: TimeZone = .current) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return base.appending(path: formatter.string(from: date), directoryHint: .isDirectory)
    }
}
