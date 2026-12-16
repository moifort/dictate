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

/// Mean power of the first channel for each second, linear.
func powers(_ name: String) throws -> [Double] {
    let file = try AVAudioFile(forReading: folder.appendingPathComponent(name))
    let format = file.processingFormat
    print("\(name): \(file.fileFormat.channelCount) ch, \(file.fileFormat.sampleRate) Hz, \(String(format: "%.1f", Double(file.length) / format.sampleRate)) s — \(file.fileFormat)")
    guard file.length > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
    else { return [] }
    try file.read(into: buffer)
    guard let channel = buffer.floatChannelData?[0] else { return [] }
    let second = Int(format.sampleRate)
    let frames = Int(buffer.frameLength)
    var result: [Double] = []
    var start = 0
    while start < frames {
        let end = min(start + second, frames)
        var sum = 0.0
        for index in start..<end {
            let sample = Double(channel[index])
            sum += sample * sample
        }
        result.append(sum / Double(end - start))
        start = end
    }
    return result
}

func decibels(_ power: Double) -> Double { power > 0 ? 10 * log10(power) : -.infinity }
func show(_ power: Double) -> String { String(format: "%7.1f", decibels(power)) }
func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }

let system = try powers("system.caf")
let microphone = try powers("microphone.caf")

print("\n   s  system dB  mic dB")
for index in 0..<max(system.count, microphone.count) {
    let left = index < system.count ? show(system[index]) : "      -"
    let right = index < microphone.count ? show(microphone[index]) : "      -"
    print(String(format: "%4d", index + 1), "  \(left)  \(right)")
}

// Seconds where the system track plays (above -45 dBFS) vs is silent (below -65).
let count = min(system.count, microphone.count)
let playing = (0..<count).filter { decibels(system[$0]) > -45 }
let silent = (0..<count).filter { decibels(system[$0]) < -65 }
let micPlaying = mean(playing.map { microphone[$0] })
let micSilent = mean(silent.map { microphone[$0] })
print("\nsystem playing: \(playing.count) s, system \(show(mean(playing.map { system[$0] }))) dB, mic \(show(micPlaying)) dB")
print("system silent:  \(silent.count) s, mic \(show(micSilent)) dB")
print("echo on mic above its silent level: \(String(format: "%.1f", decibels(micPlaying) - decibels(micSilent))) dB")
print("(the user must stay quiet in both parts for this figure to mean echo)")
