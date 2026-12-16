import AppKit
import DictateKit
import Foundation
import Observation

enum MeetingOutput: Equatable {
    case none
    case working(MeetingAction)
    /// The result, saved as Markdown and copied.
    case done(MeetingAction, text: String, file: URL)
    case failed(MeetingAction, String)
}

/// The results window's state for one call: the participants' names, the
/// action run on the transcript, its Markdown saved under
/// `~/Documents/Dictate/Meetings/` and copied to the clipboard.
@Observable
final class MeetingResults {
    private(set) var call: TranscribedCall?
    /// The names the user gave the participants, by number.
    var names: [Int: String] = [:]
    private(set) var output: MeetingOutput = .none
    /// Claude is reading the transcript for the participants' names.
    private(set) var isSuggestingNames = false
    /// The participants whose name Claude filled in, for the user to check.
    private(set) var suggestedNames: Set<Int> = []
    var customPrompt = ""
    /// The custom prompts kept for later calls.
    private(set) var templates: [String]

    @ObservationIgnored private let writer: MeetingWriting
    @ObservationIgnored private let language: () -> String
    @ObservationIgnored private let exportFolder: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let copy: (String) -> Void
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var namesJob: Task<Void, Never>?

    nonisolated static let templatesKey = "meetingPromptTemplates"
    nonisolated static var defaultExportFolder: URL {
        URL.documentsDirectory.appending(path: "Dictate/Meetings", directoryHint: .isDirectory)
    }

    init(
        writer: MeetingWriting,
        language: @escaping () -> String,
        exportFolder: URL = MeetingResults.defaultExportFolder,
        defaults: UserDefaults = .standard,
        copy: @escaping (String) -> Void = { MeetingResults.copyToPasteboard($0) }
    ) {
        self.writer = writer
        self.language = language
        self.exportFolder = exportFolder
        self.defaults = defaults
        self.copy = copy
        templates = defaults.stringArray(forKey: Self.templatesKey) ?? []
    }

    /// The participants, in the order they first speak.
    var participants: [Int] {
        var seen: [Int] = []
        for line in call?.lines ?? [] {
            if case .participant(let number) = line.speaker, !seen.contains(number) { seen.append(number) }
        }
        return seen
    }

    var isWorking: Bool {
        if case .working = output { true } else { false }
    }

    /// Shows another call: names and result start over.
    func load(_ call: TranscribedCall) {
        guard call != self.call else { return }
        job?.cancel()
        namesJob?.cancel()
        self.call = call
        names = [:]
        suggestedNames = []
        isSuggestingNames = false
        output = .none
        suggestNames()
    }

    /// Fills in the names the conversation gives, leaving those the user
    /// typed alone. Nothing to do with no other participant.
    private func suggestNames() {
        guard let call, !participants.isEmpty else { return }
        let prompt = MeetingAction.namesPrompt(participants: participants)
        let transcript = MeetingTranscription.text(of: call.lines)
        isSuggestingNames = true
        namesJob = Task {
            defer { isSuggestingNames = false }
            do {
                let reply = try await writer.write(systemPrompt: prompt, transcript: transcript)
                try Task.checkCancellation()
                for (number, name) in MeetingAction.names(fromReply: reply)
                where participants.contains(number) && (names[number] ?? "").isEmpty {
                    names[number] = name
                    suggestedNames.insert(number)
                }
            } catch is CancellationError {
                return
            } catch {
                // Only a convenience: the fields stay empty.
                Log.meeting.error("names not suggested: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The user's own name for a participant: no longer a suggestion.
    func rename(_ number: Int, to name: String) {
        names[number] = name
        suggestedNames.remove(number)
    }

    /// Waits for the names Claude is looking for.
    func waitUntilNamesSuggested() async {
        await namesJob?.value
    }

    func run(_ action: MeetingAction) {
        guard let call else { return }
        job?.cancel()
        output = .working(action)
        let transcript = MeetingTranscription.text(of: call.lines, names: names)
        let prompt = action.systemPrompt(language: language())
        job = Task {
            do {
                let text =
                    if let prompt {
                        try await writer.write(systemPrompt: prompt, transcript: transcript)
                    } else {
                        transcript
                    }
                try Task.checkCancellation()
                let markdown = Self.markdown(text, action: action, call: call)
                let file = try save(markdown, action: action, call: call)
                copy(markdown)
                output = .done(action, text: text, file: file)
            } catch is CancellationError {
                return
            } catch {
                Log.meeting.error("meeting action failed: \(error.localizedDescription, privacy: .public)")
                if !(error is MeetingWriterError) {
                    ErrorReporter.capture(error, "meeting action failed", category: "meeting")
                }
                output = .failed(action, error.localizedDescription)
            }
        }
    }

    /// Waits for the action under way.
    func waitUntilDone() async {
        await job?.value
    }

    func saveTemplate() {
        let prompt = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !templates.contains(prompt) else { return }
        templates.append(prompt)
        defaults.set(templates, forKey: Self.templatesKey)
    }

    func removeTemplate(_ prompt: String) {
        templates.removeAll { $0 == prompt }
        defaults.set(templates, forKey: Self.templatesKey)
    }

    /// "# Compte rendu — 16 déc. 2026 à 13:21", then the result.
    static func markdown(_ text: String, action: MeetingAction, call: TranscribedCall) -> String {
        let date = startDate(of: call).map { " — " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        return "# \(action.title)\(date)\n\n\(text.trimmingCharacters(in: .whitespacesAndNewlines))\n"
    }

    /// "2026-12-16 13-21-58 Compte rendu.md": a new action replaces the
    /// same action's earlier file.
    static func fileName(action: MeetingAction, call: TranscribedCall) -> String {
        "\(call.recording.folder.lastPathComponent) \(action.title).md"
    }

    private func save(_ markdown: String, action: MeetingAction, call: TranscribedCall) throws -> URL {
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        let file = exportFolder.appending(path: Self.fileName(action: action, call: call))
        try Data(markdown.utf8).write(to: file, options: .atomic)
        return file
    }

    /// The call's start, from its folder's name.
    private static func startDate(of call: TranscribedCall) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return formatter.date(from: call.recording.folder.lastPathComponent)
    }

    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
