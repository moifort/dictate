import SwiftUI

struct MenuContent: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        updateItem
        if let statusLine {
            Text(statusLine)
        }
        if let error = model.lastError {
            Text(error)
            if model.claudeNeedsSignIn {
                if model.claudeCLI.isSigningIn {
                    Text("Connexion à Claude dans le navigateur…")
                } else {
                    Button("Se reconnecter à Claude…") { model.signInToClaude() }
                }
            }
        }
        if !model.setup.isComplete {
            Button("Terminer la configuration…") { open { openWindow(.setup) } }
        }
        Divider()
        meetingItems
        Divider()
        Button("Statistiques…") { open { openWindow(.stats) } }
        if model.settings.suggestVocabulary {
            let suggestions = model.pendingVocabularySuggestions
            if !suggestions.isEmpty {
                Menu("Suggestions de vocabulaire (\(suggestions.count))") {
                    ForEach(suggestions) { suggestion in
                        Menu(suggestion.term) {
                            Text(suggestion.reasonDescription)
                            Button("Ajouter au lexique") { model.acceptVocabularySuggestion(suggestion) }
                            Button("Ignorer") { model.ignoreVocabularySuggestion(suggestion) }
                        }
                    }
                }
            }
        }
        if model.settings.keepEvaluationCorpus {
            Button("Évaluer le corpus (\(model.corpus.entries.count) dictées)…") { Alerts.showEvaluation(of: model.corpus) }
                .disabled(model.corpus.entries.isEmpty)
        }
        Button("Vérifier les autorisations…") {
            model.checkPermissions()
            open { openWindow(.permissions) }
        }
        Button("Réglages…") { open { openSettings() } }
            .keyboardShortcut(",")
        Divider()
        Button("Quitter Dictate") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// The version, then the update to install or a way to look for one. The App Store
    /// installs its own updates, so there it only names the version.
    @ViewBuilder private var updateItem: some View {
        let updater = model.updater
        Text("Dictate \(updater.currentVersion)")
        if !Distribution.isAppStore {
            switch updater.state {
            case .checking:
                Text("Recherche d'une mise à jour…")
            case .downloading(let fraction):
                Text("Téléchargement de la mise à jour… \(fraction.percentText)")
            case .installing:
                Text("Installation de la mise à jour…")
            case .idle, .available, .failed:
                if let release = updater.available {
                    Button("Redémarrer pour installer la mise à jour \(release.version)") {
                        // A failure, or a copy that cannot replace itself, is explained in the window.
                        if updater.canInstall, !isFailed(updater.state) {
                            updater.install()
                        } else {
                            open { openWindow(.update) }
                        }
                    }
                } else {
                    // The update window shows the search, then the result: up to date or what is new.
                    Button("Rechercher une mise à jour…") {
                        open { openWindow(.update) }
                        Task { await updater.check() }
                    }
                }
            }
        }
    }

    /// Start or stop a call's recording, and find the last one.
    @ViewBuilder private var meetingItems: some View {
        let meeting = model.meeting
        switch meeting.phase {
        case .idle:
            Button("Enregistrer l'appel") { meeting.start() }
            if let error = meeting.lastError {
                Text(error)
            }
        case .starting:
            Text("Enregistrement de l'appel…")
        case .recording:
            Button("Arrêter l'enregistrement de l'appel") { meeting.stop() }
        }
        switch model.meetingTranscription.state {
        case .idle:
            EmptyView()
        case .transcribing:
            Text("Transcription de l'appel…")
        case .done(let call):
            Button("Afficher les résultats de l'appel…") { model.meetingWindow.show(call) }
        case .failed(let message):
            Text("Transcription impossible : \(message)")
        }
        if let recording = meeting.lastRecording, !meeting.isActive {
            Button("Afficher le dernier appel dans le Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([recording.folder])
            }
        }
    }

    private func isFailed(_ state: Updater.State) -> Bool {
        if case .failed = state { true } else { false }
    }

    /// Nothing to say while everything works: only problems and progress show.
    private var statusLine: String? {
        let engine = model.transcriber.engine.displayName
        return switch model.transcriber.state {
        case .notLoaded, .loading: String(localized: "Chargement de \(engine)…")
        case .downloading(let fraction): String(localized: "Téléchargement de \(engine)… \(fraction.percentText)")
        case .failed(let message): String(localized: "\(engine) indisponible : \(message)")
        case .ready: model.hotkeyActive ? boosterStatusLine : String(localized: "Touche \(model.settings.pushToTalkKey.displayName) inactive")
        }
    }

    /// Only its download: the rest is in the settings, and dictation never waits for it.
    private var boosterStatusLine: String? {
        guard case .downloading(let fraction) = model.booster.state else { return nil }
        return String(localized: "Téléchargement du modèle de vocabulaire… \(fraction.percentText)")
    }

    /// An accessory app must be activated for its windows to come forward.
    private func open(_ action: () -> Void) {
        NSApp.activate()
        action()
    }
}
