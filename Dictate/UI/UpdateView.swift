import SwiftUI

/// What is new, and a button to install it.
struct UpdateView: View {
    let updater: Updater
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var renderedNotes = AttributedString()

    /// Coarse state for layout animation so download progress ticks do not re-trigger `.snappy`.
    private var animationPhase: Int {
        switch updater.state {
        case .idle: 0
        case .checking: 1
        case .available: 2
        case .downloading: 3
        case .installing: 4
        case .failed: 5
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title.weight(.semibold))
                Text("Vous utilisez la version \(updater.currentVersion).")
                    .foregroundStyle(.secondary)
            }

            if !updater.releases.isEmpty {
                ScrollView {
                    Text(renderedNotes)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }

            status

            HStack {
                Spacer()
                Button("Plus tard") { dismissWindow(.update) }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("Installer et relancer") { updater.install() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(updater.available == nil || updater.isBusy || !updater.canInstall)
            }
            .controlSize(.large)
        }
        .padding(36)
        .frame(width: 520)
        .animation(.snappy, value: animationPhase)
        .task(id: updater.releases) {
            renderedNotes = Self.renderNotes(for: updater.releases)
        }
    }

    private var title: String {
        if updater.state == .checking { return String(localized: "Recherche en cours") }
        return updater.available.map { "Dictate \($0.version)" } ?? String(localized: "Dictate est à jour")
    }

    private static func renderNotes(for releases: [Release]) -> AttributedString {
        let markdown = releases.reversed().map { "**\($0.version)**\n\n\($0.notes.isEmpty ? String(localized: "Pas de notes.") : $0.notes)" }
            .joined(separator: "\n\n")
        return (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }

    @ViewBuilder
    private var status: some View {
        switch updater.state {
        case .checking:
            ProgressStatus("Recherche de mises à jour…")
        case .downloading(let fraction):
            ProgressView(value: fraction) { Text("Téléchargement…").font(.caption).foregroundStyle(.secondary) }
        case .installing:
            ProgressStatus("Installation…")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
        default:
            if updater.installBlocker == .notInstalled {
                Hint("Cette copie tourne depuis un dossier de build : installez-la dans Applications pour la mettre à jour.")
            } else if let blocker = updater.installBlocker {
                Hint(blocker.localizedDescription)
            }
        }
    }
}
