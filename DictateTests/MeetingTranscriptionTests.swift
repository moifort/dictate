import DictateKit
import Foundation
import Testing

@testable import Dictate

@MainActor
struct MeetingTranscriptionTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "MeetingTranscriptionTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func recording() throws -> MeetingRecording {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return MeetingRecording(
            folder: folder, microphone: folder.appending(path: "microphone.caf"),
            system: folder.appending(path: "system.caf"), duration: .seconds(60)
        )
    }

    @Test func linesReadAsTimedSpeakers() {
        let text = MeetingTranscription.text(of: [
            MeetingLine(start: 0, speaker: .me, text: "Bonjour."),
            MeetingLine(start: 723.4, speaker: .participant(2), text: "Salut."),
        ])

        #expect(text == "[00:00:00] Moi : Bonjour.\n[00:12:03] Participant 2 : Salut.\n")
    }

    @Test func namesReplaceTheParticipantsNumbers() {
        let lines = [
            MeetingLine(start: 0, speaker: .participant(1), text: "Oui."),
            MeetingLine(start: 2, speaker: .participant(2), text: "Non."),
        ]

        #expect(
            MeetingTranscription.text(of: lines, names: [1: " Paul ", 2: " "])
                == "[00:00:00] Paul : Oui.\n[00:00:02] Participant 2 : Non.\n")
    }

    @Test func theTextIsWrittenNextToTheAudio() async throws {
        let transcription = MeetingTranscription { _ in [MeetingLine(start: 1, speaker: .me, text: "Test.")] }
        defer { try? FileManager.default.removeItem(at: folder) }

        transcription.transcribe(try recording())
        #expect(transcription.state == .transcribing)
        await transcription.waitUntilDone()

        let file = folder.appending(path: MeetingTranscription.fileName)
        let lines = [MeetingLine(start: 1, speaker: .me, text: "Test.")]
        #expect(transcription.state == .done(TranscribedCall(recording: try recording(), lines: lines, file: file)))
        #expect(try String(contentsOf: file, encoding: .utf8) == "[00:00:01] Moi : Test.\n")
    }

    @Test func aFailureIsShown() async throws {
        struct Broken: LocalizedError {
            var errorDescription: String? { "cassé" }
        }
        let transcription = MeetingTranscription { _ in throw Broken() }
        defer { try? FileManager.default.removeItem(at: folder) }

        transcription.transcribe(try recording())
        await transcription.waitUntilDone()

        #expect(transcription.state == .failed("cassé"))
    }
}
