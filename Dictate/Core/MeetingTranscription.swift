import DictateKit
import Foundation
import Observation

enum MeetingTranscriptionState: Equatable {
    case idle
    case transcribing
    /// The text file written next to the call's audio.
    case done(URL)
    case failed(String)
}

/// Transcribes each finished call in the background and writes its timed
/// lines next to the audio, as `transcription.txt`.
@Observable
final class MeetingTranscription {
    nonisolated static let fileName = "transcription.txt"

    private(set) var state: MeetingTranscriptionState = .idle

    @ObservationIgnored private let lines: (MeetingRecording) async throws -> [MeetingLine]
    @ObservationIgnored private var work: Task<Void, Never>?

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
                let text = Self.text(of: try await lines(recording))
                let file = recording.folder.appending(path: Self.fileName)
                try Data(text.utf8).write(to: file, options: .atomic)
                state = .done(file)
            } catch {
                Log.meeting.error("call transcription failed: \(error.localizedDescription, privacy: .public)")
                ErrorReporter.capture(error, "call transcription failed", category: "meeting")
                state = .failed(error.localizedDescription)
            }
        }
    }

    /// Waits for the transcriptions under way.
    func waitUntilDone() async {
        await work?.value
    }

    /// "[00:12:03] Moi : …", one line per turn.
    static func text(of lines: [MeetingLine]) -> String {
        lines.map { line in
            let speaker =
                switch line.speaker {
                case .me: String(localized: "Moi")
                case .participant(let number): String(localized: "Participant \(number)")
                }
            return "[\(MeetingTranscript.timestamp(line.start))] \(speaker) : \(line.text)\n"
        }.joined()
    }
}
