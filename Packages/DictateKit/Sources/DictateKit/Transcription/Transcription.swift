import Foundation

/// What a transcriber heard: the text, and how sure it was of each word when
/// the engine reports it.
public nonisolated struct Transcription: Equatable, Sendable {
    /// One space-delimited word of the transcript, with any punctuation the
    /// model attached to it, e.g. `"push,"`.
    public struct Word: Equatable, Sendable {
        public var text: String
        /// Probability, from 0 to 1, the model gave its least certain sub-word token.
        public var confidence: Float

        public init(text: String, confidence: Float) {
            self.text = text
            self.confidence = confidence
        }
    }

    public var text: String
    /// In transcript order; empty when the engine reports no confidence.
    public var words: [Word]
    /// The custom vocabulary was searched for in the audio and the transcript
    /// rescored against it, whether or not a word changed.
    public var vocabularyBoosted: Bool

    public init(text: String, words: [Word] = [], vocabularyBoosted: Bool = false) {
        self.text = text
        self.words = words
        self.vocabularyBoosted = vocabularyBoosted
    }

    /// The least certain word, nil when the engine reports no confidence.
    public var lowestConfidence: Float? { words.map(\.confidence).min() }

    private static let alphanumerics = CharacterSet.alphanumerics

    /// Groups SentencePiece sub-word tokens into words: a piece starting with a
    /// space or `▁` opens a new word, the others extend the current one.
    ///
    /// A word is only as reliable as its weakest piece, so it takes their
    /// minimum. Punctuation pieces are left out of it when the word has
    /// letters: a hesitant comma says nothing about the spelling of the word.
    public static func words(fromTokens tokens: [(piece: String, confidence: Float)]) -> [Word] {
        var words: [Word] = []
        words.reserveCapacity(tokens.count / 2 + 1)
        var text = ""
        var minSpelled: Float?
        var minAny: Float?

        func flush() {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            words.append(Word(text: trimmed, confidence: minSpelled ?? minAny ?? 0))
        }

        for (piece, confidence) in tokens where !piece.isEmpty {
            let normalized = piece.contains("\u{2581}") ? piece.replacingOccurrences(of: "\u{2581}", with: " ") : piece
            if normalized.hasPrefix(" ") {
                flush()
                text = ""
                minSpelled = nil
                minAny = nil
            }
            text += normalized
            minAny = minAny.map { min($0, confidence) } ?? confidence
            if normalized.unicodeScalars.contains(where: { alphanumerics.contains($0) }) {
                minSpelled = minSpelled.map { min($0, confidence) } ?? confidence
            }
        }
        flush()
        return words
    }
}
