import Foundation

/// The reviewer sometimes leaves a leading "Bon," even in "Bon, on y va ?".
/// Only trim a detached interjection before a clear sentence opening. Leave
/// ambiguous phrases ("bon, mais cher"), quotes and body text to the reviewer.
nonisolated enum FrenchFillers {
    /// Once the filler is gone, a question or a qualification can be all
    /// that distinguishes the dictation from a more assertive model reply.
    static func cleanedReply(_ reply: String, localEdit: String) -> String {
        var trimmed = removingPrefix(from: reply) ?? reply
        if localEdit.hasSuffix("?"), trimmed.hasSuffix(".") {
            trimmed = trimmed.dropLast() + " ?"
        }
        // Prefer the local edit if the model's only other edit is to drop
        // an expression of doubt or a negation.
        let qualifier = /\h+(?:peut-être|probablement|sans doute|pas|jamais)\b/
        if let match = localEdit.firstMatch(of: qualifier.ignoresCase()),
            localEdit.replacingCharacters(in: match.range, with: "") == trimmed
        {
            return localEdit
        }
        return trimmed
    }

    static func removingPrefix(from text: String) -> String? {
        let opening = /^(?:bon|euh+),\h+(?:(?:bon|euh+|ben|alors|du coup|en fait|voilà),\h+)*/
        guard let match = text.prefixMatch(of: opening.ignoresCase()) else { return nil }
        let rest = text[match.range.upperBound...]
        let sentence = /^(?:[jc]['’]|(?:je|tu|il|elle|on|nous|vous|ils|elles|ça|ce|est-ce|merci|voici)\b)/
        guard rest.prefixMatch(of: sentence.ignoresCase()) != nil, let first = rest.first else { return nil }
        return text.first?.isUppercase == true ? first.uppercased() + rest.dropFirst() : String(rest)
    }
}
