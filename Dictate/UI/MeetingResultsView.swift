import AppKit
import DictateKit
import SwiftUI

/// After a call: name the participants, pick what to make of the
/// transcript, read the result, already saved and copied.
struct MeetingResultsView: View {
    @Bindable var results: MeetingResults

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if !results.participants.isEmpty { participants }
            actions
            customPrompt
            Divider()
            output
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 520, idealHeight: 640, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Appel enregistré").font(.title2.bold())
            if let call = results.call {
                Text(Self.subtitle(call)).foregroundStyle(.secondary)
            }
        }
    }

    private var participants: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Participants").font(.headline)
                if results.isSuggestingNames {
                    ProgressView().controlSize(.small)
                    Text("Claude cherche les prénoms…").font(.callout).foregroundStyle(.secondary)
                } else if !results.suggestedNames.isEmpty {
                    Label("Prénoms proposés par Claude d'après la conversation : vérifiez-les.", systemImage: "sparkles")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(results.participants, id: \.self) { number in
                HStack {
                    Text(MeetingTranscription.participant(number))
                        .frame(width: 110, alignment: .leading)
                        .foregroundStyle(.secondary)
                    TextField("Nom", text: name(number))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)
                }
            }
        }
    }

    private var actions: some View {
        HStack {
            ForEach(MeetingAction.fixed) { action in
                Button(action.title) { results.run(action) }
            }
        }
        .disabled(results.isWorking)
    }

    private var customPrompt: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Demande libre").font(.headline)
                Spacer()
                if !results.templates.isEmpty {
                    Menu("Modèles") {
                        ForEach(results.templates, id: \.self) { template in
                            Button(template) { results.customPrompt = template }
                        }
                    }
                    .fixedSize()
                }
            }
            TextField("Liste les chiffres cités, rédige un tweet…", text: $results.customPrompt, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
            HStack {
                Button("Lancer") { results.run(.custom(results.customPrompt)) }
                    .disabled(prompt.isEmpty || results.isWorking)
                if results.templates.contains(prompt) {
                    Button("Retirer des modèles") { results.removeTemplate(prompt) }
                } else {
                    Button("Garder comme modèle") { results.saveTemplate() }
                        .disabled(prompt.isEmpty)
                }
            }
        }
    }

    @ViewBuilder private var output: some View {
        switch results.output {
        case .none:
            Text("Choisissez ce que vous voulez tirer de l'appel. Le résultat est enregistré dans Documents › Dictate › Meetings et copié.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        case .working(let action):
            ProgressStatus("Claude rédige : \(action.title)…")
            Spacer()
        case .done(let action, let text, let file):
            HStack {
                Label("\(action.title) enregistré et copié", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("Copier") { MeetingResults.copyToPasteboard(text) }
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            .font(.callout)
            ScrollView {
                Text(Self.rendered(text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(.background.secondary, in: .rect(cornerRadius: 8))
        case .failed(let action, let message):
            RetryRow(message: LocalizedStringKey(message)) { results.run(action) }
            Spacer()
        }
    }

    private var prompt: String {
        results.customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func name(_ number: Int) -> Binding<String> {
        Binding(get: { results.names[number] ?? "" }, set: { results.rename(number, to: $0) })
    }

    /// "16 déc. 2026 à 13:21 · 1 min 10 s"
    private static func subtitle(_ call: TranscribedCall) -> String {
        let duration = Duration.seconds(call.recording.duration.components.seconds)
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        guard let date = formatter.date(from: call.recording.folder.lastPathComponent) else { return duration }
        return "\(date.formatted(date: .abbreviated, time: .shortened)) · \(duration)"
    }

    /// Markdown shown with its emphasis, line breaks kept; headings, which
    /// inline parsing leaves as "## …", become bold lines.
    static func rendered(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = AttributedString()
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { result += AttributedString("\n") }
            let heading = line.prefix(while: { $0 == "#" })
            if !heading.isEmpty, line.dropFirst(heading.count).first == " " {
                var title = AttributedString(line.dropFirst(heading.count + 1).trimmingCharacters(in: .whitespaces))
                title.font = .headline
                result += title
            } else {
                result += (try? AttributedString(markdown: String(line), options: options)) ?? AttributedString(line)
            }
        }
        return result
    }
}

/// The results window, opened from code once a call is transcribed: an
/// AppKit window, as SwiftUI's `openWindow` needs a view to call it from.
@MainActor
final class MeetingWindow {
    let results: MeetingResults
    private var window: NSWindow?

    init(results: MeetingResults) {
        self.results = results
    }

    func show(_ call: TranscribedCall) {
        results.load(call)
        let window = self.window ?? makeWindow()
        self.window = window
        // Back in view if a display it was on went away, or the first time.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) || !window.isVisible {
            Self.center(window)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: MeetingResultsView(results: results))
        // The window keeps the size it is given: left to SwiftUI, the
        // result's text sized it, and placed it, off screen.
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = String(localized: "Appel enregistré")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 560, height: 520)
        return window
    }

    /// 640 × 640 in the middle of the screen with the pointer.
    private static func center(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 640, height: 640)).size
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        window.setFrame(
            NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height),
            display: true
        )
    }
}
