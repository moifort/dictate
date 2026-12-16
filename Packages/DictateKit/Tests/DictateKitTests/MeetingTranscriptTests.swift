import Foundation
import Testing

@testable import DictateKit

struct MeetingTranscriptTests {
    private func word(_ text: String, _ start: Double, _ end: Double? = nil) -> MeetingWord {
        MeetingWord(text: text, start: start, end: end ?? start + 0.3)
    }

    // MARK: Words from tokens

    @Test func piecesStartingAWordOpenIt() {
        let words = MeetingTranscript.words(fromTokens: [
            ("▁Bon", 0.0, 0.2, 1), ("jour", 0.2, 0.4, 1), ("▁à", 0.5, 0.6, 1), ("▁tous", 0.6, 0.9, 1), (".", 0.9, 1.0, 1),
        ])
        #expect(words == [word("Bonjour", 0.0, 0.4), word("à", 0.5, 0.6), word("tous.", 0.6, 1.0)])
    }

    /// A word is as sure as its least sure piece.
    @Test func aWordKeepsItsLeastConfidentPiece() {
        let words = MeetingTranscript.words(fromTokens: [("▁mar", 0.0, 0.2, 0.9), ("k", 0.2, 0.3, 0.2)])
        #expect(words.map(\.confidence) == [0.2])
    }

    // MARK: Noise

    /// The faint return of the user's voice on the system track: unsure
    /// English words amid a French call. Measured 0.05 to 0.37, the
    /// participants 0.96 and up.
    @Test func unsureSystemWordsAreNoise() {
        let system = [
            MeetingWord(text: "l'iPhone.", start: 21, end: 22, confidence: 0.96),
            MeetingWord(text: "Now", start: 38, end: 38.2, confidence: 0.18),
            MeetingWord(text: "it's", start: 38.3, end: 38.5, confidence: 0.37),
        ]

        #expect(MeetingTranscript.removingNoise(from: system).map(\.text) == ["l'iPhone."])
    }

    // MARK: Echo

    /// The speakers' echo: the other participants' words, a moment later on
    /// the microphone. Measured on a Meet call: all of it, none of the user's.
    @Test func theEchoOfTheOtherSideIsRemoved() {
        let system = [word("Un,", 9.4), word("2,", 10.2), word("trois", 11.0), word("c'était", 21.7)]
        let microphone = [word("Un,", 9.1), word("deux,", 10.1), word("trois", 10.9), word("C'était", 21.5), word("Salut", 30.0)]

        let kept = MeetingTranscript.removingEcho(from: microphone, heardIn: system, language: "fr")

        #expect(kept == [word("Salut", 30.0)])
    }

    /// The user saying the same word long after is not an echo.
    @Test func theSameWordLaterIsKept() {
        let system = [word("d'accord", 5.0)]
        let microphone = [word("d'accord", 8.0)]

        #expect(MeetingTranscript.removingEcho(from: microphone, heardIn: system, language: "fr") == microphone)
    }

    /// A misheard echo still matches: Parakeet hears the speakers less well.
    @Test func aCloseSpellingIsStillAnEcho() {
        let system = [word("participants", 10.0)]
        let microphone = [word("participant", 10.1)]

        #expect(MeetingTranscript.removingEcho(from: microphone, heardIn: system, language: "fr").isEmpty)
    }

    // MARK: Lines

    @Test func bothSidesInterleaveByTime() {
        let me = [word("Bonjour", 0.0), word("Paul.", 0.4)]
        let others = [word("Salut,", 1.5), word("ça", 1.9), word("va ?", 2.1)]

        let lines = MeetingTranscript.lines(me: me, others: others, turns: [])

        #expect(
            lines == [
                MeetingLine(start: 0.0, speaker: .me, text: "Bonjour Paul."),
                MeetingLine(start: 1.5, speaker: .participant(1), text: "Salut, ça va ?"),
            ])
    }

    /// Participants are numbered in the order they first speak.
    @Test func turnsNameTheOtherParticipants() {
        let others = [word("Oui.", 1.0), word("Non.", 4.0), word("Peut-être.", 7.0)]
        let turns = [
            SpeakerTurn(speaker: "S2", start: 0.5, end: 2.0),
            SpeakerTurn(speaker: "S1", start: 3.5, end: 5.0),
            SpeakerTurn(speaker: "S2", start: 6.5, end: 8.0),
        ]

        let lines = MeetingTranscript.lines(me: [], others: others, turns: turns)

        #expect(lines.map(\.speaker) == [.participant(1), .participant(2), .participant(1)])
    }

    /// A word just outside every turn goes to the nearest one.
    @Test func aWordBetweenTurnsGoesToTheNearest() {
        let others = [word("Alors", 2.1)]
        let turns = [SpeakerTurn(speaker: "A", start: 0, end: 1), SpeakerTurn(speaker: "B", start: 2.6, end: 4)]

        #expect(MeetingTranscript.lines(me: [], others: others, turns: turns).map(\.speaker) == [.participant(2)])
        #expect(MeetingTranscript.speakerNumbers(for: turns)["B"] == 2)
    }

    /// One speaker talking on after a pause starts a new, timed line.
    @Test func aLongPauseStartsANewLine() {
        let me = [word("Premier", 0.0, 0.5), word("point.", 0.5, 1.0), word("Deuxième", 5.0), word("point.", 5.4)]

        let lines = MeetingTranscript.lines(me: me, others: [], turns: [])

        #expect(lines.map(\.text) == ["Premier point.", "Deuxième point."])
        #expect(lines.map(\.start) == [0.0, 5.0])
    }

    @Test func timestampsCountHoursMinutesAndSeconds() {
        #expect(MeetingTranscript.timestamp(0) == "00:00:00")
        #expect(MeetingTranscript.timestamp(723.9) == "00:12:03")
        #expect(MeetingTranscript.timestamp(3_725) == "01:02:05")
    }
}
