import Foundation

/// Word error rate: the substitutions, deletions and insertions needed to turn
/// the hypothesis into the reference, over the number of reference words.
nonisolated enum WordErrorRate {
    /// How both texts are reduced to words before comparing them.
    struct Normalization: Equatable, Sendable {
        /// "Push" and "push" count as the same word.
        var lowercase = true
        /// Punctuation becomes a word break: "push," is "push", "l'API" is "l API".
        var stripPunctuation = true
        /// "évènement" and "evenement" count as the same word.
        var foldDiacritics = false

        static let standard = Normalization()
    }

    /// Edit counts, to add up over a corpus before dividing.
    struct Count: Equatable, Sendable {
        var errors = 0
        var referenceWords = 0

        /// Nil without reference words: nothing to be wrong about.
        var rate: Double? {
            referenceWords > 0 ? Double(errors) / Double(referenceWords) : nil
        }

        static func + (lhs: Count, rhs: Count) -> Count {
            Count(errors: lhs.errors + rhs.errors, referenceWords: lhs.referenceWords + rhs.referenceWords)
        }
    }

    private static let punctuationOrSymbol = CharacterSet.punctuationCharacters.union(.symbols)

    static func count(reference: String, hypothesis: String, normalization: Normalization = .standard) -> Count {
        count(referenceWords: words(in: reference, normalization: normalization), hypothesis: hypothesis, normalization: normalization)
    }

    static func count(referenceWords: [String], hypothesis: String, normalization: Normalization = .standard) -> Count {
        let hypothesisWords = words(in: hypothesis, normalization: normalization)
        return Count(errors: SequenceAlignment.editDistance(referenceWords, hypothesisWords), referenceWords: referenceWords.count)
    }

    static func rate(reference: String, hypothesis: String, normalization: Normalization = .standard) -> Double? {
        count(reference: reference, hypothesis: hypothesis, normalization: normalization).rate
    }

    static func words(in text: String, normalization: Normalization = .standard) -> [String] {
        var text = text
        if normalization.lowercase { text = text.lowercased() }
        if normalization.foldDiacritics { text = text.folding(options: .diacriticInsensitive, locale: nil) }
        guard normalization.stripPunctuation else {
            return text.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        var result: [String] = []
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || punctuationOrSymbol.contains(scalar) {
                if !scalars.isEmpty {
                    result.append(String(scalars))
                    scalars.removeAll(keepingCapacity: true)
                }
            } else {
                scalars.append(scalar)
            }
        }
        if !scalars.isEmpty { result.append(String(scalars)) }
        return result
    }
}
