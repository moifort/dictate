import DictateKit
import Foundation

/// What the results window makes of a call's transcript.
enum MeetingAction: Hashable, Identifiable {
    /// The timed lines as they are: no model.
    case transcript
    /// Decisions, actions with owner and due date, open points.
    case minutes
    case summary
    case followUpEmail
    /// The user's own instruction.
    case custom(String)

    static let fixed: [MeetingAction] = [.transcript, .minutes, .summary, .followUpEmail]

    var id: String {
        switch self {
        case .transcript: "transcript"
        case .minutes: "minutes"
        case .summary: "summary"
        case .followUpEmail: "followUpEmail"
        case .custom(let prompt): "custom-\(prompt)"
        }
    }

    var title: String {
        switch self {
        case .transcript: String(localized: "Transcription")
        case .minutes: String(localized: "Compte rendu")
        case .summary: String(localized: "Résumé")
        case .followUpEmail: String(localized: "Mail de suivi")
        case .custom: String(localized: "Demande libre")
        }
    }

    var needsModel: Bool { self != .transcript }

    /// The instruction for the model; nil for the transcript.
    func systemPrompt(language: String) -> String? {
        let task: String
        switch self {
        case .transcript:
            return nil
        case .minutes:
            task = """
                Write the minutes of this call in Markdown, with three sections: the decisions taken; \
                the actions, each with its owner and due date when they were said; the open points. \
                Leave out a section with nothing in it.
                """
        case .summary:
            task = "Summarize this call in five to ten lines of Markdown: what it was about and where it ended."
        case .followUpEmail:
            task = """
                Write the follow-up email the user sends the other participants after this call: \
                a greeting, what was agreed, who does what by when, a closing. Plain text, ready to paste, \
                with a subject line first.
                """
        case .custom(let prompt):
            task = "Do what the user asks about this call:\n\n\(prompt)"
        }
        return """
            You work on the transcript of a call the user recorded. Each line reads \
            "[hh:mm:ss] speaker : words". "\(MeetingTranscription.me)" is the user; \
            "\(MeetingTranscription.participant(1))", "\(MeetingTranscription.participant(2))"… are the others, \
            unless the user named them. Speech recognition made the transcript: expect misheard words \
            and fix them from context, never quote them as said.

            \(task)

            Rely only on what the transcript says: invent no name, date or figure. \
            Write in \(Self.languageName(language)). Reply with the result only, nothing before or after.
            """
    }

    /// "French" for "fr": the prompt is in English.
    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    /// Asks which participant is who, when the conversation says it.
    static func namesPrompt(participants: [Int]) -> String {
        let keys = participants.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
            You read the transcript of a call the user recorded. Each line reads \
            "[hh:mm:ss] speaker : words". "\(MeetingTranscription.me)" is the user; the others are \
            numbered: "\(MeetingTranscription.participant(1))", "\(MeetingTranscription.participant(2))"…

            Find each numbered participant's name when the conversation gives it: they introduce \
            themselves, someone calls them by it, or speaks of them in a way that leaves no doubt. \
            Speech recognition may have misheard a name: write it as it most likely is.

            Reply with a JSON object only, its keys \(keys), each value the name or null. \
            Null whenever the transcript does not show it: never guess.
            """
    }

    /// The names in the model's reply, by participant number; nil and empty values left out.
    static func names(fromReply reply: String) -> [Int: String] {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
            let object = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any]
        else { return [:] }
        var names: [Int: String] = [:]
        for (key, value) in object {
            guard let number = Int(key), let name = value as? String else { continue }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { names[number] = trimmed }
        }
        return names
    }
}
