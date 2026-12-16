import Foundation

/// A word of a text, as the vocabulary suggestions see it.
nonisolated struct TermToken: Equatable, Sendable {
    /// The word without the punctuation around it nor a French elision: "l'API," is "API".
    let text: String
    /// Lowercased, accents folded, letters and digits only: what tells two words apart.
    let key: String
    /// First word of the text, of a line or after `.`, `!`, `?` or `…`: a capital there says nothing.
    let sentenceInitial: Bool
}

/// Splits text into words and tells which ones look like vocabulary terms.
nonisolated enum TermTokenizer {
    private static let alphanumerics = CharacterSet.alphanumerics
    private static let edgeCharacters = CharacterSet.punctuationCharacters.union(.symbols)

    static func tokens(in text: String) -> [TermToken] {
        var tokens: [TermToken] = []
        var boundary = true
        var chunkStart: String.Index?

        func flush(upTo end: String.Index) {
            guard let start = chunkStart else { return }
            chunkStart = nil
            let chunk = text[start..<end]
            let text = word(in: chunk)
            let key = key(of: text)
            if !key.isEmpty {
                tokens.append(TermToken(text: text, key: key, sentenceInitial: boundary))
                boundary = false
            }
            if endsSentence(chunk) { boundary = true }
        }

        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character.isWhitespace {
                flush(upTo: index)
                if character.isNewline { boundary = true }
            } else if chunkStart == nil {
                chunkStart = index
            }
            index = text.index(after: index)
        }
        flush(upTo: text.endIndex)
        return tokens
    }

    /// Whether the word is worth spelling out to the reviewer: a name, an acronym,
    /// mixed case, digits, or a technical token like `node.js` or `C++`.
    static func looksLikeTerm(_ token: TermToken) -> Bool {
        let text = token.text
        // "C++" and "C#" have a single letter of key.
        if text.hasSuffix("++") || text.hasSuffix("#"), text.contains(where: \.isLetter) { return true }
        guard token.key.count >= 2, text.contains(where: \.isLetter), !stopWords.contains(token.key) else { return false }
        // Contractions ("I'm", "don't"), emails and links are not terms.
        guard !text.contains(where: { $0 == "'" || $0 == "’" || $0 == "@" }), !text.contains("://") else { return false }
        if text.contains(where: \.isNumber) { return true }
        if text.dropFirst().contains(where: \.isUppercase) { return true }
        if isTechnical(text) { return true }
        return text.first?.isUppercase == true && !token.sentenceInitial
    }

    /// `node.js`, `snake_case`: a dot or an underscore inside the word, with
    /// at least two letters on one side, unlike "e.g".
    private static func isTechnical(_ text: String) -> Bool {
        guard text.contains(".") || text.contains("_") else { return false }
        let parts = text.split(whereSeparator: { $0 == "." || $0 == "_" })
        return parts.count >= 2 && parts.contains { $0.count >= 2 }
    }

    /// Lowercase key of a word or phrase, for comparisons that ignore case,
    /// accents and punctuation: "node.js" is "nodejs", "Aurélien" is "aurelien".
    /// `+` and `#` stay, since they make another term: "C++" and "C#" are not "C".
    /// The one normalisation of terms, for the corrections and the suggestions.
    static func key(of text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(text.utf8.count)
            for byte in text.utf8 {
                switch byte {
                case 0x41...0x5A: bytes.append(byte + 32)  // A-Z -> a-z
                case 0x61...0x7A, 0x30...0x39, 0x2B, 0x23: bytes.append(byte)  // a-z, 0-9, +, #
                default: break
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        return String(
            String.UnicodeScalarView(
                text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    .unicodeScalars.filter { alphanumerics.contains($0) || $0 == "+" || $0 == "#" }
            ))
    }

    /// The chunk without surrounding punctuation, French elision or English possessive.
    private static func word(in chunk: Substring) -> String {
        var word = chunk
        while let first = word.first, isEdge(first) { word.removeFirst() }
        // "C++" and "C#" keep their tail.
        while let last = word.last, isEdge(last), last != "+", last != "#" { word.removeLast() }
        if let apostrophe = word.firstIndex(where: { $0 == "'" || $0 == "’" }) {
            let head = word[..<apostrophe].lowercased()
            let tail = word[word.index(after: apostrophe)...]
            if elisions.contains(head) {
                word = tail
            } else if tail == "s" {
                word = word[..<apostrophe]
            }
        }
        return String(word)
    }

    private static func isEdge(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { edgeCharacters.contains($0) }
    }

    private static func endsSentence(_ chunk: Substring) -> Bool {
        let trimmed = chunk.reversed().drop { "\"'»”’)]*".contains($0) }
        return trimmed.first.map { ".!?…".contains($0) } ?? false
    }

    private static let elisions: Set<String> = [
        "l", "d", "j", "m", "n", "s", "t", "c", "qu", "jusqu", "lorsqu", "puisqu",
    ]

    /// Capitalised often, but never a term worth adding.
    private static let stopWords: Set<String> = [
        "ok", "okay", "ps", "fyi", "tv", "mr", "mrs", "ms", "dr", "mme", "mlle", "monsieur", "madame",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december",
    ]
}

/// A word or short phrase the user replaced in a dictation, a few seconds after it was pasted.
nonisolated struct TermCorrection: Equatable, Sendable {
    /// What was pasted, e.g. "cloud".
    let wrong: String
    /// What the user wrote instead, e.g. "Claude".
    let right: String
}

/// Finds the terms the user fixed in a pasted dictation.
///
/// Both texts are aligned word by word, comparing keys (case, accents and
/// punctuation ignored): those edits are style, not vocabulary. Each run of
/// replaced words is a candidate when it is short, when the new words look
/// like a term, and when they still resemble the old ones: a mis-heard name
/// is close in spelling, a change of mind is not. Deletions, additions and
/// rewrites of most of the text are left alone.
nonisolated enum CorrectedTerms {
    static let maxWrongWords = 4
    static let maxRightWords = 3
    /// Edit distance over the longer key, beyond which the words are unrelated.
    static let maxDistanceRatio = 0.7
    /// Past this many words on each side, the alignment is not worth its cost.
    static let maxWords = 400

    static func corrections(inserted: String, corrected: String) -> [TermCorrection] {
        guard inserted != corrected else { return [] }
        let old = TermTokenizer.tokens(in: inserted)
        let new = TermTokenizer.tokens(in: corrected)
        guard !old.isEmpty, !new.isEmpty, old.count <= maxWords, new.count <= maxWords else { return [] }

        let oldKeys = old.map(\.key)
        let newKeys = new.map(\.key)
        let common = SequenceAlignment.commonSubsequence(oldKeys, newKeys)
        let unmatched = old.count - common.count
        // A rewrite of most of the text says nothing about any single word.
        guard unmatched <= max(3, old.count / 2) else { return [] }

        var previousOldEnd = 0
        var previousNewEnd = 0
        return replacedRuns(oldCount: old.count, newCount: new.count, common: common).compactMap { rawHunk -> TermCorrection? in
            let hunk = widened(rawHunk, old: old, new: new, minOld: previousOldEnd, minNew: previousNewEnd)
            previousOldEnd = max(previousOldEnd, hunk.old.upperBound)
            previousNewEnd = max(previousNewEnd, hunk.new.upperBound)
            let wrong = old[hunk.old]
            let right = new[hunk.new]
            guard !wrong.isEmpty, !right.isEmpty, wrong.count <= maxWrongWords, right.count <= maxRightWords,
                right.contains(where: TermTokenizer.looksLikeTerm)
            else { return nil }
            let wrongKey = wrong.map(\.key).joined()
            let rightKey = right.map(\.key).joined()
            let distance = SequenceAlignment.editDistance(Array(wrongKey), Array(rightKey))
            guard Double(distance) <= maxDistanceRatio * Double(max(wrongKey.count, rightKey.count)) else { return nil }
            return TermCorrection(
                wrong: wrong.map(\.text).joined(separator: " "),
                right: right.map(\.text).joined(separator: " ")
            )
        }
    }

    private struct Hunk {
        let old: Range<Int>
        let new: Range<Int>
    }

    /// Takes in the neighbours whose case changed with the run: fixing "visuel
    /// studio" into "Visual Studio" replaces one word, but the term is both.
    private static func widened(_ hunk: Hunk, old: [TermToken], new: [TermToken], minOld: Int, minNew: Int) -> Hunk {
        var oldRange = hunk.old
        var newRange = hunk.new
        while oldRange.lowerBound > minOld, newRange.lowerBound > minNew,
            old[oldRange.lowerBound - 1].key == new[newRange.lowerBound - 1].key,
            old[oldRange.lowerBound - 1].text != new[newRange.lowerBound - 1].text
        {
            oldRange = (oldRange.lowerBound - 1)..<oldRange.upperBound
            newRange = (newRange.lowerBound - 1)..<newRange.upperBound
        }
        while oldRange.upperBound < old.count, newRange.upperBound < new.count,
            old[oldRange.upperBound].key == new[newRange.upperBound].key,
            old[oldRange.upperBound].text != new[newRange.upperBound].text
        {
            oldRange = oldRange.lowerBound..<(oldRange.upperBound + 1)
            newRange = newRange.lowerBound..<(newRange.upperBound + 1)
        }
        return Hunk(old: oldRange, new: newRange)
    }

    /// The runs of words between two matches of the longest common subsequence.
    private static func replacedRuns(oldCount: Int, newCount: Int, common: [(Int, Int)]) -> [Hunk] {
        var hunks: [Hunk] = []
        var oldStart = 0
        var newStart = 0
        for (keptOld, keptNew) in common {
            if oldStart < keptOld || newStart < keptNew {
                hunks.append(Hunk(old: oldStart..<keptOld, new: newStart..<keptNew))
            }
            oldStart = keptOld + 1
            newStart = keptNew + 1
        }
        if oldStart < oldCount || newStart < newCount {
            hunks.append(Hunk(old: oldStart..<oldCount, new: newStart..<newCount))
        }
        return hunks
    }
}

/// The names and technical words already written in the field, before the cursor.
nonisolated enum RecurringTerms {
    /// Each term once, in order of appearance. The first word is skipped: the
    /// text is the end of the field, and may start in the middle of a word.
    static func terms(in precedingText: String) -> [String] {
        var seen: Set<String> = []
        return TermTokenizer.tokens(in: precedingText).dropFirst()
            .filter(TermTokenizer.looksLikeTerm)
            .filter { seen.insert($0.key).inserted }
            .map(\.text)
    }
}
