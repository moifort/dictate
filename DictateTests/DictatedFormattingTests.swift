import Testing

@testable import Dictate

struct DictatedFormattingTests {
    @Test(arguments: [
        ("Pour demain deux points à la ligne", 5),
        ("Retour à la ligne", 4),
        ("Liste à puces le pain le lait", 3),
        ("C'est en gras très important fin du gras", 5),
        ("Il vient point d'interrogation", 3),
        ("Titre principal compte rendu", 2),
        ("New line, bullet list", 4),
        ("Déploie la branche sur staging.", 0),
    ])
    func commandWordsAreCounted(transcript: String, expected: Int) {
        #expect(DictatedFormatting.commandWordCount(in: transcript) == expected)
    }

    @Test func lineBreaksInTheReplyAreForgivenInAnyLanguage() {
        #expect(DictatedFormatting.forgivenWords(transcript: "Einkauf Doppelpunkt neue Zeile Brot", reply: "Einkauf:\n- Brot") == 3)
        #expect(DictatedFormatting.forgivenWords(transcript: "Tout va bien", reply: "Tout va bien.") == 0)
    }
}
