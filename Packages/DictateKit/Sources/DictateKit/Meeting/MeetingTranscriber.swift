import FluidAudio
import Foundation

/// Tells the voices of the system track apart, with FluidAudio's offline
/// pipeline (segmentation, speaker embeddings, VBx clustering). Its models
/// are fetched on first use.
public actor MeetingDiarizer {
    private let folder: URL
    private var manager: OfflineDiarizerManager?

    public init(folder: URL) {
        self.folder = folder
    }

    public func turns(in url: URL) async throws -> [SpeakerTurn] {
        // Not Sendable: this actor runs one call at a time, so it never
        // sees two at once.
        nonisolated(unsafe) let manager = try await prepared()
        let result = try await manager.process(url)
        return result.segments.map {
            SpeakerTurn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }
    }

    private func prepared() async throws -> OfflineDiarizerManager {
        if let manager { return manager }
        nonisolated(unsafe) let manager = OfflineDiarizerManager()
        try await manager.prepareModels(directory: folder)
        self.manager = manager
        return manager
    }
}

/// A recorded call as timed lines: both tracks transcribed by Parakeet, the
/// speakers' echo removed from the microphone's words, the other
/// participants told apart.
public final class MeetingTranscriber: Sendable {
    private let engine: ParakeetEngine
    private let diarizer: MeetingDiarizer

    public init(engine: ParakeetEngine, diarizer: MeetingDiarizer) {
        self.engine = engine
        self.diarizer = diarizer
    }

    /// Without the diarizer (its models could not be fetched, the track is
    /// silent), every other voice is participant 1.
    @concurrent
    public func lines(of recording: MeetingRecording, language: String) async throws -> [MeetingLine] {
        let clock = ContinuousClock()
        let start = clock.now
        let microphone = try await engine.transcribe(file: recording.microphone, language: language)
        let heard = try await engine.transcribe(file: recording.system, language: language)
        let system = MeetingTranscript.removingNoise(from: heard)
        let transcribed = clock.now
        var turns: [SpeakerTurn] = []
        if !system.isEmpty {
            do {
                turns = try await diarizer.turns(in: recording.system)
            } catch {
                Log.meeting.error("diarization failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        let matched = MeetingTranscript.removingEcho(from: microphone, heardIn: system, language: language)
        let me = Self.removingQuietEcho(from: microphone, matched: matched, recording: recording)
        let speakers = Set(turns.map(\.speaker)).count
        Log.meeting.info(
            """
            transcribed \(recording.duration.components.seconds) s in \((transcribed - start).milliseconds) ms, \
            diarized in \((clock.now - transcribed).milliseconds) ms: \(microphone.count) microphone words, \
            \(microphone.count - matched.count) of them echo by text, \(matched.count - me.count) by level, \
            \(system.count) system words (\(heard.count - system.count) noise), \(speakers) voices
            """)
        // Its own copy of the model, for dictation not to wait behind an hour
        // of audio: freed until the next call.
        await engine.unload()
        return MeetingTranscript.lines(me: me, others: system, turns: turns)
    }

    /// The echo the text missed, found by its level against the echo the
    /// text found. Left as it is when the levels cannot be read.
    private nonisolated static func removingQuietEcho(
        from microphone: [MeetingWord], matched: [MeetingWord], recording: MeetingRecording
    ) -> [MeetingWord] {
        guard let micLevels = try? LevelEnvelope(file: recording.microphone),
            let systemLevels = try? LevelEnvelope(file: recording.system)
        else { return matched }
        let level = { (word: MeetingWord) in
            WordLevel(
                microphone: micLevels.level(from: word.start, to: word.end),
                system: systemLevels.level(from: word.start, to: word.end)
            )
        }
        let echoed = microphone.filter { !matched.contains($0) }
        guard let gap = MeetingTranscript.echoGap(of: echoed.map(level)) else { return matched }
        return MeetingTranscript.removingQuietEcho(from: matched, levels: level, echoGap: gap)
    }
}
