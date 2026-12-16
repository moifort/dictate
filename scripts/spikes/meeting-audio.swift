// Spike: can Dictate hear both sides of a Google Meet call played on speakers?
//
// Records, for `seconds`, the Mac's output (Core Audio process tap: what the
// other participants say) and the microphone (what you say) into two files on
// the Desktop, and prints both levels every second so silence shows at once.
//
//   swift scripts/spikes/meeting-audio.swift raw 60   # microphone as Dictate opens it today
//   swift scripts/spikes/meeting-audio.swift vp 60    # microphone with Apple's echo cancellation
//
// Run it from Terminal during a call. macOS asks Terminal for the microphone
// and for "system audio recording" the first time; refused, the files are
// silent. Not part of the app: throw it away once the questions are answered.

import AVFoundation
import CoreAudio
import Foundation

let arguments = CommandLine.arguments
let mode = arguments.count > 1 ? arguments[1] : "raw"
let seconds = arguments.count > 2 ? Double(arguments[2]) ?? 30 : 30
guard mode == "raw" || mode == "vp" else {
    fputs("usage: swift meeting-audio.swift raw|vp [seconds]\n", stderr)
    exit(2)
}

let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
let folder = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Desktop/meeting-spike/\(stamp)-\(mode)", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func check(_ status: OSStatus, _ what: String) {
    guard status == noErr else {
        fputs("\(what) failed: OSStatus \(status)\n", stderr)
        exit(1)
    }
}

/// Peak of the first channel, kept between two prints.
final class Meter {
    private let lock = NSLock()
    private var peak: Float = 0

    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        var local: Float = 0
        for index in 0..<Int(buffer.frameLength) { local = max(local, abs(channel[index])) }
        lock.lock()
        peak = max(peak, local)
        lock.unlock()
    }

    /// dBFS since the last call, -inf for digital silence.
    func take() -> String {
        lock.lock()
        let value = peak
        peak = 0
        lock.unlock()
        return value == 0 ? "  -inf" : String(format: "%6.1f", 20 * log10(value))
    }
}

func defaultOutputUID() -> String {
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device), "default output device")
    var uid: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    address.mSelector = kAudioDevicePropertyDeviceUID
    check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid), "output device UID")
    return uid!.takeRetainedValue() as String
}

/// Everything the Mac plays, through a private aggregate device holding a global tap.
final class SystemAudio {
    let meter = Meter()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let queue = DispatchQueue(label: "spike.system-audio")

    func start(writingTo url: URL) throws {
        let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tap.uuid = UUID()
        tap.name = "Dictate meeting spike"
        tap.isPrivate = true
        tap.muteBehavior = .unmuted
        check(AudioHardwareCreateProcessTap(tap, &tapID), "AudioHardwareCreateProcessTap")

        let outputUID = defaultOutputUID()
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Dictate meeting spike",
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
        check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID), "AudioHardwareCreateAggregateDevice")

        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &stream), "tap format")
        guard let format = AVAudioFormat(streamDescription: &stream) else {
            fputs("unsupported tap format\n", stderr)
            exit(1)
        }
        print("system audio: \(format)")
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        self.file = file
        let meter = meter
        check(
            AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
                meter.measure(buffer)
                try? file.write(from: buffer)
            },
            "AudioDeviceCreateIOProcIDWithBlock"
        )
        check(AudioDeviceStart(aggregateID, procID), "AudioDeviceStart")
    }

    func stop() {
        AudioDeviceStop(aggregateID, procID)
        if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        AudioHardwareDestroyProcessTap(tapID)
        queue.sync { file = nil }
    }
}

/// The default input, with or without the voice processing unit.
final class Microphone {
    let meter = Meter()
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?

    func start(writingTo url: URL, voiceProcessing: Bool) throws {
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Meet must keep its volume: no ducking of the other apps.
            input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                enableAdvancedDucking: false,
                duckingLevel: .min
            )
        }
        _ = engine.mainMixerNode
        let format = input.outputFormat(forBus: 0)
        print("microphone (\(mode)): \(format)")
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        self.file = file
        let meter = meter
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            meter.measure(buffer)
            try? file.write(from: buffer)
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        file = nil
    }
}

let system = SystemAudio()
let microphone = Microphone()
try system.start(writingTo: folder.appending(path: "system.caf"))
try microphone.start(writingTo: folder.appending(path: "microphone.caf"), voiceProcessing: mode == "vp")

print("recording \(Int(seconds)) s into \(folder.path)")
print("   s   system dBFS   mic dBFS")
var elapsed = 0
let timer = Timer(timeInterval: 1, repeats: true) { _ in
    elapsed += 1
    print(String(format: "%4d", elapsed), "     \(system.meter.take())     \(microphone.meter.take())")
}
RunLoop.main.add(timer, forMode: .common)
RunLoop.main.run(until: Date().addingTimeInterval(seconds))
timer.invalidate()

microphone.stop()
system.stop()
print("done: open \(folder.path)")
