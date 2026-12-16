import Foundation

/// One transcribed word and when it was said, in seconds from the start.
public nonisolated struct MeetingWord: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    /// Parakeet's probability for its least certain piece, from 0 to 1.
    public var confidence: Float

    public init(text: String, start: Double, end: Double, confidence: Float = 1) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// A word's loudness on each track, in dB.
public nonisolated struct WordLevel: Equatable, Sendable {
    public var microphone: Double
    public var system: Double

    public init(microphone: Double, system: Double) {
        self.microphone = microphone
        self.system = system
    }
}

/// A stretch of the system track the diarizer gave to one voice.
public nonisolated struct SpeakerTurn: Equatable, Sendable {
    /// The diarizer's own label: only tells voices apart.
    public var speaker: String
    public var start: Double
    public var end: Double

    public init(speaker: String, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

public nonisolated enum MeetingSpeaker: Hashable, Sendable, Codable {
    /// The microphone: the user.
    case me
    /// Another participant, numbered from 1 in the order they first speak.
    case participant(Int)
}

/// One speaker's words until the other side talks or a long pause.
public nonisolated struct MeetingLine: Equatable, Sendable, Codable {
    public var start: Double
    public var speaker: MeetingSpeaker
    public var text: String

    public init(start: Double, speaker: MeetingSpeaker, text: String) {
        self.start = start
        self.speaker = speaker
        self.text = text
    }
}

/// Turns the two transcribed tracks of a call into timed lines: the speakers'
/// echo comes off the microphone's words, the system's words go to the voices
/// the diarizer found, and both sides interleave by time.
public nonisolated enum MeetingTranscript {
    /// Groups SentencePiece tokens into words: a piece starting with U+2581
    /// opens one.
    public static func words(
        fromTokens tokens: [(piece: String, start: Double, end: Double, confidence: Float)]
    ) -> [MeetingWord] {
        var words: [MeetingWord] = []
        for token in tokens where !token.piece.isEmpty {
            let piece = token.piece.replacingOccurrences(of: "\u{2581}", with: " ")
            if piece.hasPrefix(" ") || words.isEmpty {
                words.append(
                    MeetingWord(
                        text: piece.trimmingCharacters(in: .whitespaces), start: token.start, end: token.end,
                        confidence: token.confidence
                    ))
            } else {
                words[words.count - 1].text += piece
                words[words.count - 1].end = token.end
                words[words.count - 1].confidence = min(words[words.count - 1].confidence, token.confidence)
            }
        }
        return words.filter { !$0.text.isEmpty }
    }

    // MARK: Echo

    /// How far apart an echoed word may start from its original. The echo
    /// came 0.1 to 0.3 s off on a Meet call; Parakeet's timings jitter too.
    public static let echoWindow = 1.5
    /// How close two spellings must be, from 0 to 1, to be one word heard twice.
    public static let echoSimilarity = 0.75

    /// The microphone's words minus those that repeat, at the same moment, a
    /// word of the system track: on speakers, the microphone hears the other
    /// participants too. Measured on a Meet call: all the echo went, none of
    /// the user's words.
    public static func removingEcho(
        from microphone: [MeetingWord], heardIn system: [MeetingWord], language: String,
        window: Double = echoWindow, similarity: Double = echoSimilarity
    ) -> [MeetingWord] {
        let normalizer = Normalizer(language: language)
        let heard = system.map { (start: $0.start, key: normalizer.key($0.text)) }
        // Both lists run in time order: only the system words near each one are compared.
        var first = 0
        return microphone.filter { word in
            while first < heard.count, heard[first].start < word.start - window { first += 1 }
            let key = normalizer.key(word.text)
            var index = first
            while index < heard.count, heard[index].start <= word.start + window {
                if Self.similarity(heard[index].key, key) >= similarity { return false }
                index += 1
            }
            return true
        }
    }

    /// Compares words as heard: case, accents and punctuation aside, and
    /// numbers spelled out, since Parakeet writes "2" on one track and "deux"
    /// on the other.
    private struct Normalizer {
        let spellOut: NumberFormatter
        let locale: Locale

        init(language: String) {
            locale = Locale(identifier: language)
            spellOut = NumberFormatter()
            spellOut.locale = locale
            spellOut.numberStyle = .spellOut
        }

        func key(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .punctuationCharacters)
            let spelled = Int(trimmed).flatMap { spellOut.string(from: NSNumber(value: $0)) } ?? text
            return
                spelled
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
                .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
                .map(String.init).joined()
        }
    }

    /// 1 minus the edit distance over the longer length.
    static func similarity(_ left: String, _ right: String) -> Double {
        let a = Array(left)
        let b = Array(right)
        guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1 : 0 }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return 1 - Double(previous[b.count]) / Double(max(a.count, b.count))
    }

    // MARK: Echo by level

    /// Past text matching, the echo left is words heard differently on the
    /// two tracks ("comptes" for "points"). They keep the echo's mark: on a
    /// Meet call they reached the microphone about 45 dB under their level
    /// on the system track, the user's own words while the system was silent.
    /// A word is echo when the system is loud over it and the microphone no
    /// louder than the echo found by text, give or take `echoMargin`.
    public static let echoMargin = 6.0
    /// Under this, the system track is silent over the word: no echo to fear.
    public static let loudSystem = -50.0
    /// Fewer echoed words than this, and the level of the echo is not known.
    public static let echoSamples = 5

    /// How far under the system track the echo reaches the microphone, in
    /// dB: the median gap over the words the text matching found. Nil with
    /// too few of them, as with headphones.
    public static func echoGap(of echoed: [WordLevel]) -> Double? {
        let gaps = echoed.filter { $0.system >= loudSystem }.map { $0.system - $0.microphone }.sorted()
        guard gaps.count >= echoSamples else { return nil }
        return gaps[gaps.count / 2]
    }

    /// The words whose levels mark them as echo, given the call's echo gap.
    public static func removingQuietEcho(
        from words: [MeetingWord], levels: (MeetingWord) -> WordLevel, echoGap: Double, margin: Double = echoMargin
    ) -> [MeetingWord] {
        words.filter { word in
            let level = levels(word)
            return level.system < loudSystem || level.system - level.microphone < echoGap - margin
        }
    }

    // MARK: Noise

    /// Below this, a word of the system track is noise, not a participant.
    /// Measured on a Meet call: the participants' words scored 0.96 to 1; the
    /// faint return of the user's own voice came out as English words scoring
    /// 0.05 to 0.37.
    public static let systemConfidence: Float = 0.5

    /// The system track's words Parakeet is sure enough of. Not applied to
    /// the microphone: a doubtful word there is still more likely the user's.
    public static func removingNoise(from system: [MeetingWord], threshold: Float = systemConfidence) -> [MeetingWord] {
        system.filter { $0.confidence >= threshold }
    }

    // MARK: Lines

    /// Past this silence, one speaker's words start a new timed line.
    public static let linePause = 2.0

    /// At most this many words said over someone else's speech, who then
    /// goes on, are an aside: they come after that speech rather than cut it.
    public static let asideWords = 3

    /// Both sides' words as timed lines. `others` are the system track's
    /// words, echo already removed from `me`; `turns` tell the voices apart.
    /// A speaker's words run on until someone else speaks, or `pause` of
    /// silence; a short aside ("oui", "d'accord") over them is set after.
    public static func lines(
        me: [MeetingWord], others: [MeetingWord], turns: [SpeakerTurn], pause: Double = linePause
    ) -> [MeetingLine] {
        let numbers = speakerNumbers(for: turns)
        let spoken =
            me.map { (word: $0, speaker: MeetingSpeaker.me) }
            + others.map { (word: $0, speaker: speaker(of: $0, turns: turns, numbers: numbers)) }
        // Runs of one speaker's consecutive words.
        var runs: [Run] = []
        for (word, speaker) in spoken.sorted(by: { $0.word.start < $1.word.start }) {
            if runs.last?.speaker == speaker {
                runs[runs.count - 1].words.append(word)
            } else {
                runs.append(Run(speaker: speaker, words: [word]))
            }
        }
        // Asides set after the speech they interrupt.
        var ordered: [Run] = []
        var current: Run?
        var asides: [Run] = []
        for (index, run) in runs.enumerated() {
            guard var speech = current else {
                current = run
                continue
            }
            if run.speaker == speech.speaker {
                speech.words += run.words
                current = speech
                continue
            }
            if run.words.count <= asideWords, index + 1 < runs.count, runs[index + 1].speaker == speech.speaker,
                let resumes = runs[index + 1].words.first?.start, let stopped = speech.words.last?.end,
                resumes - stopped <= pause
            {
                asides.append(run)
                continue
            }
            ordered.append(speech)
            ordered += asides
            asides = []
            current = run
        }
        if let current { ordered.append(current) }
        ordered += asides
        // Each run cut at its long pauses.
        var lines: [MeetingLine] = []
        for run in ordered {
            var lastEnd = -Double.infinity
            for word in run.words {
                if word.start - lastEnd <= pause, let last = lines.last, last.speaker == run.speaker {
                    lines[lines.count - 1].text += " " + word.text
                } else {
                    lines.append(MeetingLine(start: word.start, speaker: run.speaker, text: word.text))
                }
                lastEnd = max(lastEnd, word.end)
            }
        }
        return lines
    }

    private struct Run {
        var speaker: MeetingSpeaker
        var words: [MeetingWord]
    }

    /// Each diarizer label's participant number, in the order they first speak.
    static func speakerNumbers(for turns: [SpeakerTurn]) -> [String: Int] {
        var numbers: [String: Int] = [:]
        for turn in turns.sorted(by: { $0.start < $1.start }) where numbers[turn.speaker] == nil {
            numbers[turn.speaker] = numbers.count + 1
        }
        return numbers
    }

    /// The turn holding the word's middle, else the nearest; participant 1
    /// when the diarizer found nobody.
    private static func speaker(of word: MeetingWord, turns: [SpeakerTurn], numbers: [String: Int]) -> MeetingSpeaker {
        let middle = (word.start + word.end) / 2
        let nearest = turns.min { distance(middle, $0) < distance(middle, $1) }
        return .participant(nearest.flatMap { numbers[$0.speaker] } ?? 1)
    }

    private static func distance(_ time: Double, _ turn: SpeakerTurn) -> Double {
        time < turn.start ? turn.start - time : time > turn.end ? time - turn.end : 0
    }

    /// "00:12:03": hours always, so lines align in a long call.
    public static func timestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}
