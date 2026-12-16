// Companion of meeting-audio.swift: RMS per second of the two tracks of one
// spike run, and how loud the microphone is while the system track plays
// compared with while it is silent (the echo left on the microphone).
//
//   swift scripts/spikes/meeting-audio-levels.swift ~/Desktop/meeting-spike/<stamp>-<mode>

import AVFoundation
import Foundation

let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    fputs("usage: swift meeting-audio-levels.swift <spike folder>\n", stderr)
    exit(2)
}
let folder = URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath, isDirectory: true)

/// Mean power for each second, linear, one array per channel.
func powers(_ name: String) throws -> [[Double]] {
    let file = try AVAudioFile(forReading: folder.appendingPathComponent(name))
    let format = file.processingFormat
    print("\(name): \(file.fileFormat.channelCount) ch, \(file.fileFormat.sampleRate) Hz, \(String(format: "%.1f", Double(file.length) / format.sampleRate)) s")
    guard file.length > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
    else { return [] }
    try file.read(into: buffer)
    guard let channels = buffer.floatChannelData else { return [] }
    let second = Int(format.sampleRate)
    let frames = Int(buffer.frameLength)
    return (0..<Int(format.channelCount)).map { channel in
        var result: [Double] = []
        var start = 0
        while start < frames {
            let end = min(start + second, frames)
            var sum = 0.0
            for index in start..<end {
                let sample = Double(channels[channel][index * buffer.stride])
                sum += sample * sample
            }
            result.append(sum / Double(end - start))
            start = end
        }
        return result
    }
}

func decibels(_ power: Double) -> Double { power > 0 ? 10 * log10(power) : -.infinity }
func show(_ power: Double) -> String { String(format: "%7.1f", decibels(power)) }
func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }

let system = try powers("system.caf").first ?? []
let microphoneChannels = try powers("microphone.caf")
let microphone = microphoneChannels.first ?? []

print("\n   s  system dB  mic ch0 dB")
for index in 0..<max(system.count, microphone.count) {
    let left = index < system.count ? show(system[index]) : "      -"
    let right = index < microphone.count ? show(microphone[index]) : "      -"
    print(String(format: "%4d", index + 1), "  \(left)  \(right)")
}

// Seconds where the system track plays (above -45 dBFS) vs is silent (below -65).
let count = min(system.count, microphone.count)
let playing = (0..<count).filter { decibels(system[$0]) > -45 }
let silent = (0..<count).filter { decibels(system[$0]) < -65 }
print("\nsystem playing: \(playing.count) s at \(show(mean(playing.map { system[$0] }))) dB; silent: \(silent.count) s")
print("channel  mic playing  mic silent  echo")
for (channel, values) in microphoneChannels.enumerated() {
    let micPlaying = mean(playing.filter { $0 < values.count }.map { values[$0] })
    let micSilent = mean(silent.filter { $0 < values.count }.map { values[$0] })
    print(String(format: "%7d", channel), "    \(show(micPlaying))     \(show(micSilent))  \(String(format: "%5.1f", decibels(micPlaying) - decibels(micSilent)))")
}
print("(the user must stay quiet in both parts for echo to mean echo)")
