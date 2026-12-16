import DictateKit
import Foundation
import Testing

@testable import Dictate

@MainActor
final class FakeMeetingWriter: MeetingWriting {
    var reply = "Résultat."
    /// The reply to the request for the participants' names.
    var namesReply = "{}"
    var failure: Error?
    private(set) var requests: [(systemPrompt: String, transcript: String)] = []

    /// The requests other than the one for the names.
    var actions: [(systemPrompt: String, transcript: String)] {
        requests.filter { !$0.systemPrompt.contains("JSON object") }
    }

    func write(systemPrompt: String, transcript: String) async throws -> String {
        requests.append((systemPrompt, transcript))
        if systemPrompt.contains("JSON object") { return namesReply }
        if let failure { throw failure }
        return reply
    }
}

@MainActor
struct MeetingResultsTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "MeetingResultsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let defaults = UserDefaults(suiteName: "MeetingResultsTests-\(UUID().uuidString)")!

    private var call: TranscribedCall {
        let recordingFolder = URL(filePath: "/tmp/2026-12-16 13-21-58", directoryHint: .isDirectory)
        return TranscribedCall(
            recording: MeetingRecording(
                folder: recordingFolder, microphone: recordingFolder.appending(path: "microphone.caf"),
                system: recordingFolder.appending(path: "system.caf"), duration: .seconds(70)
            ),
            lines: [
                MeetingLine(start: 0, speaker: .me, text: "On livre jeudi ?"),
                MeetingLine(start: 3, speaker: .participant(2), text: "Oui, je m'en charge."),
                MeetingLine(start: 6, speaker: .participant(1), text: "D'accord."),
            ],
            file: recordingFolder.appending(path: "transcription.txt")
        )
    }

    private func makeResults(_ writer: FakeMeetingWriter, copied: @escaping (String) -> Void = { _ in }) -> MeetingResults {
        let results = MeetingResults(writer: writer, language: { "fr" }, exportFolder: folder, defaults: defaults, copy: copied)
        results.load(call)
        return results
    }

    @Test func participantsComeInTheOrderTheySpeak() {
        #expect(makeResults(FakeMeetingWriter()).participants == [2, 1])
    }

    /// The transcript needs no model: it is saved and copied as it is.
    @Test func theTranscriptIsSavedAndCopiedWithoutAModel() async throws {
        let writer = FakeMeetingWriter()
        var copied: [String] = []
        let results = makeResults(writer) { copied.append($0) }
        defer { try? FileManager.default.removeItem(at: folder) }

        results.run(.transcript)
        await results.waitUntilDone()

        let file = folder.appending(path: "2026-12-16 13-21-58 Transcription.md")
        guard case .done(.transcript, let text, file) = results.output else {
            Issue.record("unexpected output \(results.output)")
            return
        }
        #expect(writer.actions.isEmpty)
        #expect(text.hasPrefix("[00:00:00] Moi : On livre jeudi ?\n"))
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.hasPrefix("# Transcription — "))
        #expect(saved.hasSuffix("[00:00:06] Participant 1 : D'accord.\n"))
        #expect(copied == [saved])
    }

    /// The model reads the names the user gave, and answers in the call's language.
    @Test func minutesAskTheModelWithTheNamesGiven() async throws {
        let writer = FakeMeetingWriter()
        let results = makeResults(writer)
        defer { try? FileManager.default.removeItem(at: folder) }
        await results.waitUntilNamesSuggested()
        results.rename(2, to: "Paul")

        results.run(.minutes)
        #expect(results.isWorking)
        await results.waitUntilDone()

        let request = try #require(writer.actions.first)
        #expect(request.transcript.contains("[00:00:03] Paul : Oui, je m'en charge."))
        #expect(request.systemPrompt.contains("Write in French."))
        #expect(request.systemPrompt.contains("owner and due date"))
        guard case .done(.minutes, "Résultat.", _) = results.output else {
            Issue.record("unexpected output \(results.output)")
            return
        }
    }

    /// The names the conversation gives fill the empty fields, marked as
    /// Claude's; a name the user typed stays.
    @Test func namesSaidInTheCallAreSuggested() async {
        let writer = FakeMeetingWriter()
        writer.namesReply = "Voici : {\"1\": \"Julie\", \"2\": \"Marc\", \"3\": \"Personne\"}"
        let results = MeetingResults(
            writer: writer, language: { "fr" }, exportFolder: folder, defaults: defaults, copy: { _ in })
        results.load(call)
        results.rename(1, to: "Paul")
        await results.waitUntilNamesSuggested()

        #expect(results.names == [1: "Paul", 2: "Marc"])
        #expect(results.suggestedNames == [2])
        #expect(writer.requests.first?.systemPrompt.contains("\"2\", \"1\"") == true)

        results.rename(2, to: "Marco")
        #expect(results.suggestedNames.isEmpty)
    }

    @Test func headingsShowWithoutTheirHashes() {
        let shown = String(MeetingResultsView.rendered("## Points ouverts\n\n- **Binarium** : à trancher").characters)
        #expect(shown == "Points ouverts\n\n- Binarium : à trancher")
    }

    @Test func aReplyWithoutNamesLeavesTheFieldsEmpty() {
        #expect(MeetingAction.names(fromReply: "{\"1\": null, \"2\": \"  \"}").isEmpty)
        #expect(MeetingAction.names(fromReply: "Je ne sais pas.").isEmpty)
    }

    @Test func aCustomPromptCarriesTheUsersWords() async throws {
        let writer = FakeMeetingWriter()
        let results = makeResults(writer)
        defer { try? FileManager.default.removeItem(at: folder) }

        results.run(.custom("Liste les chiffres cités."))
        await results.waitUntilDone()

        #expect(writer.actions.first?.systemPrompt.contains("Liste les chiffres cités.") == true)
    }

    @Test func aFailureIsShown() async {
        struct Broken: LocalizedError {
            var errorDescription: String? { "hors ligne" }
        }
        let writer = FakeMeetingWriter()
        writer.failure = Broken()
        let results = makeResults(writer)

        results.run(.summary)
        await results.waitUntilDone()

        #expect(results.output == .failed(.summary, "hors ligne"))
    }

    @Test func templatesAreKeptAcrossLaunches() {
        let results = makeResults(FakeMeetingWriter())
        results.customPrompt = "  Liste les risques.  "
        results.saveTemplate()
        results.saveTemplate()

        #expect(results.templates == ["Liste les risques."])
        #expect(makeResults(FakeMeetingWriter()).templates == ["Liste les risques."])

        results.removeTemplate("Liste les risques.")
        #expect(makeResults(FakeMeetingWriter()).templates.isEmpty)
    }

    @Test func anotherCallStartsOver() {
        let results = makeResults(FakeMeetingWriter())
        results.names = [1: "Paul"]
        var other = call
        other.lines = []

        results.load(other)

        #expect(results.names.isEmpty)
        #expect(results.output == .none)
    }

    @Test func aSlowModelTimesOut() async {
        await #expect(throws: MeetingWriterError.timedOut) {
            try await MeetingWriter.withTimeout(.milliseconds(20)) {
                try await Task.sleep(for: .seconds(5))
                return "late"
            }
        }
    }
}
