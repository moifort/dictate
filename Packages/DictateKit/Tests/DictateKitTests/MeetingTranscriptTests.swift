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

    /// "on", "attend" said over a participant who goes on: the
    /// participant's sentence stays whole, the aside comes after it.
    @Test func aShortAsideComesAfterTheSpeechItInterrupts() {
        let others = [word("Est-ce", 62.4), word("qu'on", 62.6), word("m'entend ?", 63.0), word("Voilà.", 64.3)]
        let me = [word("bon,", 62.7)]

        let lines = MeetingTranscript.lines(me: me, others: others, turns: [])

        #expect(
            lines == [
                MeetingLine(start: 62.4, speaker: .participant(1), text: "Est-ce qu'on m'entend ? Voilà."),
                MeetingLine(start: 62.7, speaker: .me, text: "bon,"),
            ])
    }

    /// More than a few words, or the other one does not resume: a turn of its own.
    @Test func aLongerInterruptionIsATurn() {
        let others = [word("Alors", 0), word("voilà.", 0.4), word("Oui.", 3)]
        let me = [word("Attends,", 0.8), word("je", 1.1), word("reprends", 1.4), word("ça.", 1.8)]

        let lines = MeetingTranscript.lines(me: me, others: others, turns: [])

        #expect(lines.map(\.speaker) == [.participant(1), .me, .participant(1)])
    }

    // MARK: Echo by level

    /// Levels measured on a Meet call (dB): the echo 43 to 48 under the
    /// system track; "comptes" and "loger", misheard echo, the same; the
    /// user's words over a silent system.
    @Test func echoMisheardIsCaughtByItsLevel() throws {
        let echoed = [(-69.0, -26.0), (-64, -18), (-64, -19), (-65, -20), (-67, -22), (-67, -20)]
            .map { WordLevel(microphone: $0.0, system: $0.1) }
        let gap = try #require(MeetingTranscript.echoGap(of: echoed))
        #expect(gap > 43 && gap < 48)

        let words = [word("comptes,", 74.5), word("loger", 81.1), word("Tout", 91.5), word("on", 64.2)]
        let levels: [Double: WordLevel] = [
            74.5: WordLevel(microphone: -66, system: -18),
            81.1: WordLevel(microphone: -66, system: -19),
            91.5: WordLevel(microphone: -61, system: -94),
            // Louder on the microphone than echo: the user, over the call.
            64.2: WordLevel(microphone: -60, system: -25),
        ]

        let kept = MeetingTranscript.removingQuietEcho(from: words, levels: { levels[$0.start]! }, echoGap: gap)

        #expect(kept.map(\.text) == ["Tout", "on"])
    }

    /// With headphones nothing echoes: no gap to go by, nothing removed.
    @Test func withoutEchoTheLevelIsUnknown() {
        #expect(MeetingTranscript.echoGap(of: [WordLevel(microphone: -70, system: -25)]) == nil)
    }

    @Test func timestampsCountHoursMinutesAndSeconds() {
        #expect(MeetingTranscript.timestamp(0) == "00:00:00")
        #expect(MeetingTranscript.timestamp(723.9) == "00:12:03")
        #expect(MeetingTranscript.timestamp(3_725) == "01:02:05")
    }
}
