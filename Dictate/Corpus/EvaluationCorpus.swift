import DictateKit
import Foundation
import Observation

/// Real dictations kept on this Mac to measure the engines' word error rate:
/// a WAV file each, and one JSON line per dictation in `entries.jsonl`.
///
/// Opt-in, never uploaded: the text and the audio stay in this folder, and
/// errors reported to Sentry say what failed, never what was said.
@Observable
final class EvaluationCorpus {
    private(set) var entries: [CorpusEntry]

    @ObservationIgnored let folder: URL
    @ObservationIgnored private let entriesFile: JSONLinesFile<CorpusEntry>
    /// Bumped by `deleteAll()` so in-flight writes from earlier dictations do
    /// not recreate a deleted corpus.
    @ObservationIgnored private var generation = 0

    /// One folder per bundle identifier, like the statistics: a Debug build
    /// must not mix its test dictations into the release's corpus.
    static var defaultFolder: URL {
        AppPaths().corpus
    }

    init(folder: URL = EvaluationCorpus.defaultFolder) {
        self.folder = folder
        entriesFile = JSONLinesFile(folder.appending(path: "entries.jsonl"))
        entries = entriesFile.load()
    }

    /// Waits for the user's fixes, then keeps the dictation.
    func record(_ sample: DictationSample) async {
        let startGeneration = generation
        let reference = await sample.followUp?.value?.corrected
        guard generation == startGeneration else { return }
        await add(sample, reference: reference)
    }

    /// The audio is encoded and both files written off the main actor.
    func add(_ sample: DictationSample, reference: String?) async {
        let startGeneration = generation
        let id = UUID()
        let entry = CorpusEntry(
            id: id,
            date: sample.date,
            audioFile: "\(id.uuidString).wav",
            audio: Double(sample.samples.count) / Double(AudioAnalysis.sampleRate),
            engine: sample.engine,
            language: sample.language,
            bundleID: sample.bundleID,
            category: sample.category.rawValue,
            transcript: sample.transcript,
            inserted: sample.inserted,
            enhanced: sample.enhanced,
            reference: reference,
            vocabularyBoosted: sample.vocabularyBoosted
        )
        do {
            try await Self.write(sample.samples, to: audioURL(of: entry), entry: entry, in: entriesFile)
            guard generation == startGeneration else {
                // `deleteAll()` ran while this write was in flight: clean up the stale files.
                let staleAudio = audioURL(of: entry)
                let folder = folder
                Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: staleAudio)
                    try? FileManager.default.removeItem(at: folder)
                }
                return
            }
            entries.append(entry)
            Log.app.info("corpus: kept dictation \(self.entries.count), reference: \(reference != nil)")
        } catch {
            Log.app.error("could not save corpus entry: \(error.localizedDescription, privacy: .public)")
            ErrorReporter.capture(error, "evaluation corpus entry could not be saved", category: "corpus")
        }
    }

    @concurrent
    private nonisolated static func write(
        _ samples: [Float], to audio: URL, entry: CorpusEntry, in file: JSONLinesFile<CorpusEntry>
    ) async throws {
        try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try WAVFile.data(samples: samples).write(to: audio)
        try file.append(entry)
    }

    func audioURL(of entry: CorpusEntry) -> URL {
        folder.appending(path: entry.audioFile)
    }

    /// Removes every recording and text kept so far.
    func deleteAll() {
        generation += 1
        entries = []
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        do {
            try FileManager.default.removeItem(at: folder)
            Log.app.info("corpus deleted")
        } catch {
            Log.app.error("could not delete corpus: \(error.localizedDescription, privacy: .public)")
            ErrorReporter.capture(error, "evaluation corpus could not be deleted", category: "corpus")
        }
    }
}
