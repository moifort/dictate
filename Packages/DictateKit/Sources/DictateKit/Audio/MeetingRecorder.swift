@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// The two tracks of a recorded call, on disk.
public nonisolated struct MeetingRecording: Sendable, Equatable {
    public let folder: URL
    /// What the user said, from the default microphone. On speakers it also
    /// carries the other participants' echo, removed later from the text.
    public let microphone: URL
    /// What the Mac played: the other participants.
    public let system: URL
    public let duration: Duration

    public init(folder: URL, microphone: URL, system: URL, duration: Duration) {
        self.folder = folder
        self.microphone = microphone
        self.system = system
        self.duration = duration
    }
}

/// Records a call as two files: the default microphone (the user) and
/// everything the Mac plays but Dictate's own sounds (the other participants).
///
/// The microphone is opened raw. Apple's voice processing would remove the
/// speakers' echo, but it also takes the call's audio out of the process
/// tap (measured with Meet, see docs/meeting-recording.md).
///
/// Both tracks go straight to disk as 16 kHz mono 16-bit, what Parakeet
/// reads: about 115 MB an hour each.
public final class MeetingRecorder {
    public enum RecorderError: LocalizedError {
        /// The process tap or its aggregate device could not be created.
        case systemAudioUnavailable(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .systemAudioUnavailable: String(localized: "Le son du Mac ne peut pas être enregistré", bundle: .module)
            }
        }
    }

    public nonisolated static let microphoneFileName = "microphone.caf"
    public nonisolated static let systemFileName = "system.caf"

    private var session: Session?

    public init() {}

    public var isRecording: Bool { session != nil }

    /// Opens both sources off the main thread: a wedged device can block for
    /// seconds before it fails. The folder is created if needed.
    public func start(in folder: URL) async throws {
        guard session == nil else { return }
        let opening = Task.detached(priority: .userInitiated) { try Session(folder: folder) }
        session = try await opening.value
        Log.meeting.info("meeting recording started")
    }

    /// Stops both sources and closes the files; nil when nothing was recording.
    public func stop() -> MeetingRecording? {
        guard let session else { return nil }
        self.session = nil
        let recording = session.stop()
        Log.meeting.info("meeting recording stopped after \(recording.duration.components.seconds) s")
        return recording
    }

    /// The sources and files of one recording.
    nonisolated private final class Session: @unchecked Sendable {
        private let folder: URL
        private let microphoneWriter: MeetingTrackWriter
        private let systemWriter: MeetingTrackWriter
        private let system: SystemAudioCapture
        private let microphone: QueueCapture
        private let started = ContinuousClock.now
        private let startHostTime = AudioGetCurrentHostTime()

        init(folder: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.folder = folder
            microphoneWriter = try MeetingTrackWriter(url: folder.appending(path: MeetingRecorder.microphoneFileName))
            systemWriter = try MeetingTrackWriter(url: folder.appending(path: MeetingRecorder.systemFileName))
            let systemWriter = systemWriter
            let microphoneWriter = microphoneWriter
            let startHostTime = startHostTime
            // The output device, and the tap with it, stops while nothing
            // plays: the writer fills those gaps from each buffer's time so
            // both tracks keep the same timeline.
            system = try SystemAudioCapture { buffer, hostTime in
                systemWriter.write(buffer, at: Self.seconds(from: startHostTime, to: hostTime))
            }
            do {
                // The microphone opens a little after the tap: its buffers
                // are placed by time too.
                microphone = try QueueCapture { buffer, hostTime in
                    microphoneWriter.write(buffer, at: Self.seconds(from: startHostTime, to: hostTime))
                }
            } catch {
                system.stop()
                throw error
            }
        }

        func stop() -> MeetingRecording {
            // The writer ignores what arrives once closed.
            microphone.stopInBackground()
            system.stop()
            let end = Self.seconds(from: startHostTime, to: AudioGetCurrentHostTime())
            microphoneWriter.close(padTo: end)
            systemWriter.close(padTo: end)
            return MeetingRecording(
                folder: folder,
                microphone: folder.appending(path: MeetingRecorder.microphoneFileName),
                system: folder.appending(path: MeetingRecorder.systemFileName),
                duration: ContinuousClock.now - started
            )
        }

        private static func seconds(from start: UInt64, to time: UInt64) -> Double {
            guard time > start else { return 0 }
            return Double(AudioConvertHostTimeToNanos(time - start)) / 1_000_000_000
        }
    }
}

/// Resamples buffers of any rate to 16 kHz mono and appends them to a 16-bit file.
nonisolated final class MeetingTrackWriter: @unchecked Sendable {
    private static let rate = AudioResampler.outputFormat.sampleRate
    /// 20 ms: below this, a buffer's time is jitter, not a gap.
    private static let gapTolerance = Int(rate / 50)

    private let lock = NSLock()
    private var file: AVAudioFile?
    /// 16 kHz frames written so far, silence included.
    private var written = 0
    private var resampler: AudioResampler?
    private var resamplerFormat: AVAudioFormat?

    init(url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioResampler.outputFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// Called from the capture's queue; does nothing once closed. With
    /// `seconds`, the buffer's start since the recording began, a gap before
    /// it is written as silence.
    func write(_ buffer: AVAudioPCMBuffer, at seconds: Double? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return }
        if let seconds { pad(file, to: seconds) }
        if resamplerFormat != buffer.format {
            resampler = try? AudioResampler(inputFormat: buffer.format)
            resamplerFormat = buffer.format
        }
        guard let samples = resampler?.convert(buffer), !samples.isEmpty,
            let output = AVAudioPCMBuffer(pcmFormat: AudioResampler.outputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = output.floatChannelData?[0]
        else { return }
        output.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        append(output, to: file)
    }

    private func pad(_ file: AVAudioFile, to seconds: Double) {
        let missing = Int(seconds * Self.rate) - written
        guard missing > Self.gapTolerance,
            let silence = AVAudioPCMBuffer(pcmFormat: AudioResampler.outputFormat, frameCapacity: AVAudioFrameCount(missing)),
            let channel = silence.floatChannelData?[0]
        else { return }
        silence.frameLength = AVAudioFrameCount(missing)
        channel.update(repeating: 0, count: missing)
        append(silence, to: file)
    }

    private func append(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) {
        do {
            try file.write(from: buffer)
            written += Int(buffer.frameLength)
        } catch {
            Log.meeting.error("meeting track write failed: \(error.localizedDescription)")
        }
    }

    /// Flushes the file, after filling it with silence up to `seconds` if
    /// given: no write lands once it returns.
    func close(padTo seconds: Double? = nil) {
        lock.lock()
        if let file, let seconds { pad(file, to: seconds) }
        file = nil
        lock.unlock()
    }
}

/// Reads the process tap's samples out of the aggregate device's buffer list.
nonisolated enum TapSamples {
    /// The tap's stream is the last buffer: the output device's own input
    /// streams, which voice processing (ours or a call's) gives it, come
    /// first, and the list can change while recording. Its interleaved
    /// channels are mixed down to mono.
    static func mono(from list: UnsafePointer<AudioBufferList>) -> [Float] {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let tap = buffers.last, let data = tap.mData?.assumingMemoryBound(to: Float.self) else { return [] }
        let channels = Int(max(tap.mNumberChannels, 1))
        let frames = Int(tap.mDataByteSize) / MemoryLayout<Float>.size / channels
        guard channels > 1 else { return Array(UnsafeBufferPointer(start: data, count: frames)) }
        return (0..<frames).map { frame in
            var sum: Float = 0
            for channel in 0..<channels { sum += data[frame * channels + channel] }
            return sum / Float(channels)
        }
    }
}

/// Everything the Mac plays but this process, through a private aggregate
/// device holding a global process tap. macOS asks once for "system audio
/// recording"; refused, the tap delivers silence without an error.
nonisolated final class SystemAudioCapture: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "\(LogSubsystem.name).system-audio", qos: .userInteractive)

    /// `onBuffer` gets each buffer with the host time of its first frame.
    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer, UInt64) -> Void) throws {
        do {
            try open(onBuffer: onBuffer)
        } catch {
            stop()
            throw error
        }
    }

    private func open(onBuffer: @escaping @Sendable (AVAudioPCMBuffer, UInt64) -> Void) throws {
        let excluded = Self.ownProcessObject().map { [$0] } ?? []
        let tap = CATapDescription(monoGlobalTapButExcludeProcesses: excluded)
        tap.uuid = UUID()
        tap.name = "Dictate meeting"
        tap.isPrivate = true
        tap.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(tap, &tapID))

        let outputUID = try Self.defaultOutputUID()
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Dictate meeting",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tap.uuid.uuidString]
            ],
        ]
        try Self.check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID))

        let sampleRate = try Self.tapSampleRate(tapID)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw MeetingRecorder.RecorderError.systemAudioUnavailable(kAudioHardwareUnsupportedOperationError)
        }
        try Self.check(
            AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { now, input, inputTime, _, _ in
                let samples = TapSamples.mono(from: input)
                guard !samples.isEmpty,
                    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                    let channel = buffer.floatChannelData?[0]
                else { return }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
                let stamped = inputTime.pointee.mFlags.contains(.hostTimeValid)
                onBuffer(buffer, stamped ? inputTime.pointee.mHostTime : now.pointee.mHostTime)
            }
        )
        try Self.check(AudioDeviceStart(aggregateID, procID))
    }

    /// Synchronous: no buffer arrives once it returns. Safe after a partial open.
    func stop() {
        if aggregateID != kAudioObjectUnknown, let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        // A block still queued finishes before the device goes away.
        queue.sync {}
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw MeetingRecorder.RecorderError.systemAudioUnavailable(status) }
    }

    /// Dictate's own sounds (its start and stop cues) stay out of the track.
    private static func ownProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device))
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid))
        guard let uid else { throw MeetingRecorder.RecorderError.systemAudioUnavailable(kAudioHardwareBadDeviceError) }
        return uid.takeRetainedValue() as String
    }

    private static func tapSampleRate(_ tap: AudioObjectID) throws -> Double {
        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &stream))
        return stream.mSampleRate
    }
}
