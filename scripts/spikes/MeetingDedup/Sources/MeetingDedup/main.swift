import AVFoundation
import DictateKit
import FluidAudio
import Foundation

let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    fputs("usage: MeetingDedup <spike folder> [window seconds] [similarity]\n", stderr)
    exit(2)
}
let folder = URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath, isDirectory: true)
/// How far apart, in seconds, an echoed word may start from its original.
let window = arguments.count > 2 ? Double(arguments[2]) ?? 1.5 : 1.5
/// How close two spellings must be, from 0 to 1, to be the same word.
let threshold = arguments.count > 3 ? Double(arguments[3]) ?? 0.75 : 0.75
let models = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Application Support/Dictate/Models/parakeet-ultra", directoryHint: .isDirectory)

/// 16 kHz mono: the mean of the channels, or only `channel` when given.
func samples(_ name: String, channel: Int?) throws -> [Float] {
    let file = try AVAudioFile(forReading: folder.appending(path: name))
    let format = file.processingFormat
    guard let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
    try file.read(into: source)
    let frames = Int(source.frameLength)
    let channels = Int(format.channelCount)
    guard let data = source.floatChannelData else { return [] }
    var mono = [Float](repeating: 0, count: frames)
    let used = channel.map { [$0] } ?? Array(0..<channels)
    for index in 0..<frames {
        var sum: Float = 0
        for channel in used {
            sum += format.isInterleaved ? data[0][index * channels + channel] : data[channel][index]
        }
        mono[index] = sum / Float(used.count)
    }
    let input = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)!
    let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    let monoBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(frames))!
    monoBuffer.frameLength = AVAudioFrameCount(frames)
    mono.withUnsafeBufferPointer { monoBuffer.floatChannelData![0].update(from: $0.baseAddress!, count: frames) }
    let converter = AVAudioConverter(from: input, to: output)!
    let capacity = AVAudioFrameCount(Double(frames) * 16000 / format.sampleRate) + 1024
    let result = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity)!
    var fed = false
    var error: NSError?
    converter.convert(to: result, error: &error) { _, status in
        if fed {
            status.pointee = .endOfStream
            return nil
        }
        fed = true
        status.pointee = .haveData
        return monoBuffer
    }
    if let error { throw error }
    return Array(UnsafeBufferPointer(start: result.floatChannelData![0], count: Int(result.frameLength)))
}

struct TimedWord {
    var text: String
    var start: Double
    var key: String { Self.normalized(text) }

    /// Parakeet writes the same number "2" on one track and "deux" on the
    /// other: numbers are compared spelled out.
    static let spellOut: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "fr")
        formatter.numberStyle = .spellOut
        return formatter
    }()

    static func normalized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .punctuationCharacters)
        let spelled = Int(trimmed).flatMap { spellOut.string(from: NSNumber(value: $0)) } ?? text
        return spelled.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }
}

/// SentencePiece pieces starting with U+2581 open a word.
func words(_ timings: [TokenTiming]) -> [TimedWord] {
    var result: [TimedWord] = []
    for timing in timings where !timing.token.isEmpty {
        let piece = timing.token.replacingOccurrences(of: "\u{2581}", with: " ")
        if piece.hasPrefix(" ") || result.isEmpty {
            result.append(TimedWord(text: piece.trimmingCharacters(in: .whitespaces), start: timing.startTime))
        } else {
            result[result.count - 1].text += piece
        }
    }
    return result.filter { !$0.text.isEmpty }
}

func similarity(_ left: String, _ right: String) -> Double {
    let a = Array(left), b = Array(right)
    guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1 : 0 }
    var previous = Array(0...b.count)
    for i in 1...a.count {
        var current = [i] + Array(repeating: 0, count: b.count)
        for j in 1...b.count {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        }
        previous = current
    }
    return 1 - Double(previous[b.count]) / Double(max(a.count, b.count))
}

func stamp(_ seconds: Double) -> String { String(format: "%5.1f", seconds) }

let engine = ParakeetEngine(folder: models)
try await engine.load()
let (_, systemTimings) = try await engine.transcribe(samples: try samples("system.caf", channel: nil), language: "fr")
let (_, microphoneTimings) = try await engine.transcribe(samples: try samples("microphone.caf", channel: 0), language: "fr")
let system = words(systemTimings)
let microphone = words(microphoneTimings)

print("SYSTEM (others), \(system.count) words")
for word in system { print(stamp(word.start), word.text) }

print("\nMICROPHONE (me), \(microphone.count) words; [x] = dropped as echo, window \(window) s, similarity \(threshold)")
var kept: [TimedWord] = []
for word in microphone {
    let match = system.first { abs($0.start - word.start) <= window && similarity($0.key, word.key) >= threshold }
    if let match {
        print(stamp(word.start), "[x]", word.text, " ← \(match.text) @\(stamp(match.start))")
    } else {
        print(stamp(word.start), "   ", word.text)
        kept.append(word)
    }
}
print("\nME after de-duplication:", kept.map(\.text).joined(separator: " "))
