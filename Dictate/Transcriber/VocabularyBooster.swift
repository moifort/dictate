import DictateKit
import FluidAudio
import Foundation
import Observation

/// Searches the audio for the custom vocabulary and rewrites the words
/// Parakeet mangled, before the reviewer sees the transcript.
///
/// FluidAudio's CTC keyword spotting: a second, smaller model (Parakeet CTC
/// 110M) scores each term against the audio, and a term replaces the words it
/// sounds like only when the audio backs it better than what Parakeet wrote.
/// Experimental and off by default: that model was trained mostly on English,
/// and its effect on French dictations is still to be measured on the
/// evaluation corpus.
@Observable
final class VocabularyBooster {
    @ObservationIgnored private let loader = ModelLoader(name: "vocabulary boosting")
    var state: TranscriberState { loader.state }
    /// What the last rescoring added to the dictation, for the tests.
    @ObservationIgnored private(set) var lastDuration: Duration?
    @ObservationIgnored let modelFolder: URL
    @ObservationIgnored private let engine: any VocabularyRescoring
    /// Whether the model should be in memory: the last of `load()` and
    /// `unload()` wins, even when it came while the other was under way.
    @ObservationIgnored private var wanted = false

    init(modelDirectory: URL = ModelStorage.defaultDirectory) {
        modelFolder = Self.modelFolder(in: modelDirectory)
        engine = CtcVocabularyEngine(folder: modelFolder)
    }

    init(engine: any VocabularyRescoring, modelFolder: URL) {
        self.engine = engine
        self.modelFolder = modelFolder
    }

    /// Named after the Hugging Face repository, as FluidAudio expects.
    nonisolated static func modelFolder(in base: URL) -> URL {
        base.appending(path: Repo.parakeetCtc110m.folderName, directoryHint: .isDirectory)
    }

    nonisolated static func isModelDownloaded(in base: URL = ModelStorage.defaultDirectory) -> Bool {
        CtcModels.modelsExist(at: modelFolder(in: base))
    }

    var isModelDownloaded: Bool { engine.isModelDownloaded }

    /// Loads the model when `enabled`, frees it otherwise. Synchronous, so
    /// that calls made in a row take effect in that order.
    func setEnabled(_ enabled: Bool) {
        wanted = enabled
        // What is wanted when the task runs, whatever order the tasks run in.
        Task { wanted ? await bringIn() : await unload() }
    }

    /// Downloads the model the first time, about 100 MB, then loads it.
    func load() async {
        wanted = true
        await bringIn()
    }

    private func bringIn() async {
        await loader.load { [engine] progress in try await engine.load(progress: progress) }
        // Turned off while it loaded: the unload left it to this load.
        if !wanted { await release() }
    }

    /// Frees the model once the setting is turned off. During a load, the
    /// load frees it as soon as it ends.
    func unload() async {
        wanted = false
        guard state == .ready || state.isFailed else { return }
        await release()
    }

    private func release() async {
        loader.unloaded()
        await engine.unload()
    }

    /// The transcript rescored against `vocabulary`, or unchanged when there
    /// is nothing to look for, the model is not loaded yet, or rescoring fails.
    ///
    /// Never waits for the model: a dictation made while it downloads or
    /// loads goes through as Parakeet heard it, and starts the load if needed.
    func boost(
        _ transcription: Transcription, tokenTimings: [TokenTiming], samples: [Float], vocabulary: [String]
    ) async -> Transcription {
        guard !vocabulary.isEmpty, !tokenTimings.isEmpty, !transcription.words.isEmpty else { return transcription }
        guard state == .ready else {
            Log.dictation.info("vocabulary boosting skipped: model not ready")
            if !state.isBusy { Task { await load() } }
            return transcription
        }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let rescored = try await engine.rescore(
                text: transcription.text, tokenTimings: tokenTimings, samples: samples, vocabulary: vocabulary
            )
            let (boostedResult, replaced) = rescored.map { VocabularyBoost.applyWithCount($0, to: transcription) } ?? (transcription, 0)
            var boosted = boostedResult
            boosted.vocabularyBoosted = true
            let elapsed = clock.now - start
            lastDuration = elapsed
            // Counts only: the words are the user's.
            Log.dictation.info("vocabulary boosting took \(elapsed.milliseconds) ms, \(replaced) words replaced")
            return boosted
        } catch {
            Log.dictation.error("vocabulary boosting failed: \(error.localizedDescription, privacy: .public)")
            ErrorReporter.capture(error, "vocabulary boosting failed, plain transcript kept", category: "transcriber")
            return transcription
        }
    }
}

extension TranscriberState {
    fileprivate var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}

/// Merging the rescored text back into the transcript and its confidences.
nonisolated enum VocabularyBoost {
    /// The confidence of a word the vocabulary put in.
    ///
    /// The rescorer's scores are CTC log-likelihoods plus a context-biasing
    /// boost, on another scale than Parakeet's token probabilities: mapping
    /// one to the other would be arbitrary. A replacement both matches a term
    /// the user listed and beat Parakeet's word on the audio, so it counts as
    /// certain: flagged as doubtful, the reviewer could "fix" it back.
    static let replacedConfidence: Float = 1

    /// `rescored` laid over `transcription`: the words it kept keep their
    /// confidence, the ones it rewrote get `replacedConfidence`.
    ///
    /// The rescorer rebuilds its text from the same space-delimited words as
    /// `Transcription.words`, so the two align on the words it left alone. A
    /// replacement drops the punctuation stuck to the words it replaced:
    /// `nvidia,` becomes `NVIDIA`, so it is put back.
    ///
    /// Words are never dropped: a multi-word term can swallow its neighbour,
    /// "with Argo CD" becoming "Argo CD", and a term the user listed never
    /// stands for a word next to it.
    static func apply(_ rescored: String, to transcription: Transcription) -> Transcription {
        applyWithCount(rescored, to: transcription).transcription
    }

    /// Merges `rescored` into `transcription` and returns how many words changed,
    /// avoiding a second alignment pass for logging.
    static func applyWithCount(_ rescored: String, to transcription: Transcription) -> (transcription: Transcription, replaced: Int) {
        let old = transcription.words
        let new = rescored.split(separator: " ").map(String.init)
        guard !new.isEmpty else { return (transcription, 0) }
        guard !old.isEmpty else {
            return (Transcription(text: rescored, vocabularyBoosted: transcription.vocabularyBoosted), new.count)
        }

        var words: [Transcription.Word] = []
        words.reserveCapacity(max(old.count, new.count))
        var oldIndex = 0
        var newIndex = 0
        var replacedOld: [Transcription.Word] = []
        var replacedNew: [String] = []
        var replacedCount = 0

        func flushReplacement() {
            defer {
                replacedOld.removeAll(keepingCapacity: true)
                replacedNew.removeAll(keepingCapacity: true)
            }
            guard !replacedNew.isEmpty else {
                words += replacedOld
                return
            }
            var texts = replacedNew
            if let first = replacedOld.first?.text {
                texts[0] = leadingPunctuation(of: first, missingFrom: texts[0]) + texts[0]
            }
            if let last = replacedOld.last?.text {
                texts[texts.count - 1] += trailingPunctuation(of: last, missingFrom: texts[texts.count - 1])
            }
            replacedCount += texts.count
            words += texts.map { Transcription.Word(text: $0, confidence: replacedConfidence) }
        }

        let common = SequenceAlignment.commonSubsequence(old.map(\.text), new)
        for (keptOld, keptNew) in common {
            replacedOld += old[oldIndex..<keptOld]
            replacedNew += new[newIndex..<keptNew]
            flushReplacement()
            words.append(old[keptOld])
            oldIndex = keptOld + 1
            newIndex = keptNew + 1
        }
        replacedOld += old[oldIndex...]
        replacedNew += new[newIndex...]
        flushReplacement()

        return (
            Transcription(
                text: words.map(\.text).joined(separator: " "),
                words: words,
                vocabularyBoosted: transcription.vocabularyBoosted
            ),
            replacedCount
        )
    }

    /// Words of `boosted` that are not in `original`, for the log.
    static func replacedWordCount(from original: Transcription, to boosted: Transcription) -> Int {
        boosted.words.count - SequenceAlignment.commonSubsequence(original.words.map(\.text), boosted.words.map(\.text)).count
    }

    private static let punctuation = CharacterSet.punctuationCharacters

    private static func trailingPunctuation(of word: String, missingFrom replacement: String) -> String {
        let punctuation = String(word.reversed().prefix { isPunctuation($0) }.reversed())
        return replacement.hasSuffix(punctuation) ? "" : punctuation
    }

    private static func leadingPunctuation(of word: String, missingFrom replacement: String) -> String {
        let punctuation = String(word.prefix { isPunctuation($0) })
        return replacement.hasPrefix(punctuation) ? "" : punctuation
    }

    private static func isPunctuation(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { punctuation.contains($0) }
    }
}

/// Rescores a transcript against the audio, away from the main actor.
nonisolated protocol VocabularyRescoring: Sendable {
    var isModelDownloaded: Bool { get }
    func load(progress: @escaping @Sendable (Double) -> Void) async throws
    func unload() async
    /// The rewritten transcript, nil when no word changed.
    func rescore(text: String, tokenTimings: [TokenTiming], samples: [Float], vocabulary: [String]) async throws -> String?
}

/// Owns the CTC model and the rescorer built for the current vocabulary.
///
/// Mirrors `VocabularyBoostingSession`, FluidAudio's own glue, with two
/// differences: that session reads the tokenizer from FluidAudio's default
/// cache folder, while the app keeps every model under `ModelStorage`; and it
/// swallows inference errors, which the app wants to report.
actor CtcVocabularyEngine: VocabularyRescoring {
    private struct Loaded {
        let spotter: CtcKeywordSpotter
        let tokenizer: CtcTokenizer
    }

    private struct Session {
        let vocabulary: [String]
        let context: CustomVocabularyContext
        let rescorer: VocabularyRescorer
    }

    /// Recommended by FluidAudio for vocabularies of short terms that sound
    /// like ordinary words, which the default one is ("push", "build", "PR"):
    /// short terms get less of a boost, and the pass that proposes a term on
    /// acoustic evidence alone needs some spelling resemblance.
    static let rescorerConfig = VocabularyRescorer.Config(
        shortTermCbwTaperPivot: 5,
        spotterRescueMinSimilarity: 0.30,
        spotterRescueMultiWordMinSimilarity: 0.50
    )

    nonisolated let folder: URL
    private var loaded: Loaded?
    private let loads = SharedLoad()
    private var session: Session?

    init(folder: URL) {
        self.folder = folder
    }

    nonisolated var isModelDownloaded: Bool {
        CtcModels.modelsExist(at: folder)
    }

    /// Concurrent callers share one load, like `ParakeetEngine`.
    func load(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await loads.run(isLoaded: loaded != nil) { try await self.performLoad(progress: progress) }
    }

    private func performLoad(progress: @escaping @Sendable (Double) -> Void) async throws {
        if !CtcModels.modelsExist(at: folder) {
            let tracker = DownloadTracker(report: progress)
            try await ModelHub.download(.parakeetCtc110m, to: folder.deletingLastPathComponent()) { tracker.update($0) }
            progress(1)
        }
        let models = try await CtcModels.load(from: folder, variant: .ctc110m)
        let tokenizer = try await CtcTokenizer.load(from: folder)
        // The blank token comes right after the vocabulary.
        loaded = Loaded(spotter: CtcKeywordSpotter(models: models, blankId: models.vocabulary.count), tokenizer: tokenizer)
    }

    func unload() async {
        loaded = nil
        session = nil
    }

    func rescore(text: String, tokenTimings: [TokenTiming], samples: [Float], vocabulary: [String]) async throws -> String? {
        try await load { _ in }
        guard let loaded else { return nil }
        let session = try await session(for: vocabulary, loaded: loaded)
        guard !session.context.terms.isEmpty else { return nil }

        let spotted = try await loaded.spotter.spotKeywordsWithLogProbs(
            audioSamples: samples, customVocabulary: session.context, minScore: nil
        )
        guard !spotted.logProbs.isEmpty else { return nil }
        // Thresholds tuned to the vocabulary size, as the session does.
        let sizeConfig = ContextBiasingConstants.rescorerConfig(forVocabSize: session.context.terms.count)
        let output = session.rescorer.ctcTokenRescore(
            transcript: text,
            tokenTimings: tokenTimings,
            logProbs: spotted.logProbs,
            frameDuration: spotted.frameDuration,
            cbw: sizeConfig.cbw,
            marginSeconds: 0.5,
            minSimilarity: max(sizeConfig.minSimilarity, session.context.minSimilarity)
        )
        return output.wasModified ? output.text : nil
    }

    /// Tokenizing the terms and building the rescorer is redone only when the
    /// vocabulary changes.
    private func session(for vocabulary: [String], loaded: Loaded) async throws -> Session {
        if let session, session.vocabulary == vocabulary { return session }
        let terms = vocabulary.compactMap { text -> CustomVocabularyTerm? in
            let ids = loaded.tokenizer.encode(text)
            return ids.isEmpty ? nil : CustomVocabularyTerm(text: text, ctcTokenIds: ids)
        }
        let context = CustomVocabularyContext(terms: terms)
        let rescorer = try await VocabularyRescorer.create(
            spotter: loaded.spotter, vocabulary: context, config: Self.rescorerConfig, ctcModelDirectory: folder
        )
        let session = Session(vocabulary: vocabulary, context: context, rescorer: rescorer)
        self.session = session
        return session
    }
}
