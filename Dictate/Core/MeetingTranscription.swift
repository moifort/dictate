import DictateKit
import Foundation
import Observation

/// A call once transcribed.
struct TranscribedCall: Equatable {
    var recording: MeetingRecording
    var lines: [MeetingLine]
    /// The text file written next to the call's audio.
    var file: URL
}

enum MeetingTranscriptionState: Equatable {
    case idle
    case transcribing
    case done(TranscribedCall)
    case failed(String)
}

/// Transcribes each finished call in the background and writes its timed
/// lines next to the audio, as `transcription.txt`.
@Observable
final class MeetingTranscription {
    nonisolated static let fileName = "transcription.txt"
    /// The lines and the duration, for the results window after a relaunch.
    nonisolated static let dataFileName = "transcription.json"

    private(set) var state: MeetingTranscriptionState = .idle

    @ObservationIgnored private let lines: (MeetingRecording) async throws -> [MeetingLine]
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Once per call transcribed, to show its results.
    @ObservationIgnored var onDone: ((TranscribedCall) -> Void)?

    init(lines: @escaping (MeetingRecording) async throws -> [MeetingLine]) {
        self.lines = lines
    }

    /// A call recorded meanwhile waits for the one before.
    func transcribe(_ recording: MeetingRecording) {
        let previous = work
        state = .transcribing
        work = Task {
            await previous?.value
            state = .transcribing
            do {
                let lines = try await lines(recording)
                let file = recording.folder.appending(path: Self.fileName)
                try Data(Self.text(of: lines).utf8).write(to: file, options: .atomic)
                let saved = SavedTranscript(seconds: recording.duration.components.seconds, lines: lines)
                try JSONEncoder().encode(saved).write(to: recording.folder.appending(path: Self.dataFileName), options: .atomic)
                let call = TranscribedCall(recording: recording, lines: lines, file: file)
                state = .done(call)
                onDone?(call)
            } catch {
                Log.meeting.error("call transcription failed: \(error.localizedDescription, privacy: .public)")
                ErrorReporter.capture(error, "call transcription failed", category: "meeting")
                state = .failed(error.localizedDescription)
            }
        }
    }

    /// The last call transcribed in `folder`, from its saved lines: the
    /// results window can show it again after a relaunch.
    func restoreLatest(in folder: URL) {
        guard state == .idle,
            let folders = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        else { return }
        // Folders are named after their start: the last in order is the latest.
        for callFolder in folders.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let data = callFolder.appending(path: Self.dataFileName)
            guard let saved = try? JSONDecoder().decode(SavedTranscript.self, from: Data(contentsOf: data)) else { continue }
            let recording = MeetingRecording(
                folder: callFolder, microphone: callFolder.appending(path: MeetingRecorder.microphoneFileName),
                system: callFolder.appending(path: MeetingRecorder.systemFileName), duration: .seconds(saved.seconds)
            )
            state = .done(TranscribedCall(recording: recording, lines: saved.lines, file: callFolder.appending(path: Self.fileName)))
            return
        }
    }

    /// Waits for the transcriptions under way.
    func waitUntilDone() async {
        await work?.value
    }

    static var me: String { String(localized: "Moi") }

    static func participant(_ number: Int) -> String { String(localized: "Participant \(number)") }

    /// "[00:12:03] Moi : …", one line per turn; `names` replaces the
    /// participants' numbers with the names the user gave them.
    static func text(of lines: [MeetingLine], names: [Int: String] = [:]) -> String {
        lines.map { line in
            let speaker =
                switch line.speaker {
                case .me: me
                case .participant(let number):
                    names[number].map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
                        ?? participant(number)
                }
            return "[\(MeetingTranscript.timestamp(line.start))] \(speaker) : \(line.text)\n"
        }.joined()
    }
}

private struct SavedTranscript: Codable {
    var seconds: Int64
    var lines: [MeetingLine]
}
