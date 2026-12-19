import Foundation

/// Punctuation and layout said aloud: "deux points", "à la ligne", "liste à
/// puces", "en gras". The reviewer applies them; this knows the words that
/// vanish with them, so that the guard does not take them for lost text.
nonisolated enum DictatedFormatting {
    /// Commands, lowercased, without accents or punctuation, as
    /// `WordErrorRate.words` splits them: "point d'exclamation" is
    /// "point d exclamation". Longest first, so that "retour à la ligne"
    /// wins over "à la ligne".
    static let commands: [[String]] = [
        // Lines
        "retour a la ligne", "point a la ligne", "a la ligne", "nouvelle ligne", "saut de ligne",
        "nouveau paragraphe", "new line", "new paragraph",
        // Punctuation
        "deux points", "point virgule", "point d exclamation", "point d interrogation",
        "points de suspension", "virgule", "colon", "semicolon", "question mark", "exclamation mark",
        // Brackets and quotes
        "ouvrez la parenthese", "ouvre la parenthese", "ouvrir la parenthese",
        "fermez la parenthese", "ferme la parenthese", "fermer la parenthese",
        "fin de la parenthese", "entre parentheses",
        "ouvrez les guillemets", "ouvre les guillemets", "ouvrir les guillemets",
        "fermez les guillemets", "ferme les guillemets", "fermer les guillemets",
        "fin des guillemets", "entre guillemets",
        "open parenthesis", "close parenthesis", "open quote", "close quote",
        // Markdown
        "fin du gras", "en gras", "fin de l italique", "en italique",
        "titre principal", "sous titre", "liste a puces", "liste de puces", "liste numerotee",
        "fin de la liste", "puce", "tiret",
        "in bold", "in italics", "heading", "bullet list", "bullet point", "numbered list",
    ].map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }

    /// Words a line break stands for: "à la ligne", "new line", or their
    /// equivalent in a language without a list of its own here.
    static let wordsPerLineBreak = 3

    /// The dictated words a reply may leave out because they became
    /// punctuation or layout. A transcript has no line breaks: those of the
    /// reply were dictated, whatever the language.
    static func forgivenWords(transcript: String, reply: String) -> Int {
        let lineBreaks = reply.filter(\.isNewline).count
        return max(commandWordCount(in: transcript), lineBreaks * wordsPerLineBreak)
    }

    /// How many of the transcript's words belong to a formatting command.
    static func commandWordCount(in transcript: String) -> Int {
        let normalization = WordErrorRate.Normalization(foldDiacritics: true)
        let words = WordErrorRate.words(in: transcript, normalization: normalization)
        var count = 0
        var index = 0
        while index < words.count {
            let rest = words[index...]
            if let command = commands.first(where: { rest.starts(with: $0) }) {
                count += command.count
                index += command.count
            } else {
                index += 1
            }
        }
        return count
    }
}
