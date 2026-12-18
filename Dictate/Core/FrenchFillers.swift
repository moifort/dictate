import Foundation

/// The reviewer sometimes leaves a leading "Bon," even in "Bon, on y va ?".
/// Only trim a detached interjection before a clear sentence opening. Leave
/// ambiguous phrases ("bon, mais cher"), quotes and body text to the reviewer.
nonisolated enum FrenchFillers {
    /// Regex is not Sendable, but these are built once and only read.
    nonisolated(unsafe) private static let qualifierPattern = /\h+(?:peut-être|probablement|sans doute|pas|jamais)\b/.ignoresCase()
    nonisolated(unsafe) private static let openingPattern = /^(?:bon|euh+),\h+(?:(?:bon|euh+|ben|alors|du coup|en fait|voilà),\h+)*/.ignoresCase()
    nonisolated(unsafe) private static let sentencePattern = /^(?:[jc]['’]|(?:je|tu|il|elle|on|nous|vous|ils|elles|ça|ce|est-ce|merci|voici)\b)/.ignoresCase()

    /// Once the filler is gone, a question or a qualification can be all
    /// that distinguishes the dictation from a more assertive model reply.
    static func cleanedReply(_ reply: String, localEdit: String) -> String {
        var trimmed = removingPrefix(from: reply) ?? reply
        if localEdit.hasSuffix("?"), trimmed.hasSuffix(".") {
            trimmed = trimmed.dropLast() + " ?"
        }
        // Prefer the local edit if the model's only other edit is to drop
        // an expression of doubt or a negation.
        if let match = localEdit.firstMatch(of: qualifierPattern),
            localEdit.replacingCharacters(in: match.range, with: "") == trimmed
        {
            return localEdit
        }
        return trimmed
    }

    static func removingPrefix(from text: String) -> String? {
        guard let match = text.prefixMatch(of: openingPattern) else { return nil }
        let rest = text[match.range.upperBound...]
        guard rest.prefixMatch(of: sentencePattern) != nil, let first = rest.first else { return nil }
        return text.first?.isUppercase == true ? first.uppercased() + rest.dropFirst() : String(rest)
    }
}
