import AVFoundation
import Foundation

/// A track's loudness every 20 ms, read from its file in chunks: an hour is
/// 180,000 numbers, not 57 million samples.
public nonisolated struct LevelEnvelope: Sendable {
    public static let frameSeconds = 0.02

    /// Mean square of the samples in each frame.
    private let power: [Float]

    public init(power: [Float]) {
        self.power = power
    }

    public init(file url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frameLength = max(1, Int(format.sampleRate * Self.frameSeconds))
        let chunk = AVAudioFrameCount(frameLength * 500)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            power = []
            return
        }
        var power: [Float] = []
        power.reserveCapacity(Int(file.length) / frameLength + 1)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunk)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            let count = Int(buffer.frameLength)
            var start = 0
            while start < count {
                let end = min(count, start + frameLength)
                var sum: Float = 0
                for index in start..<end { sum += samples[index] * samples[index] }
                power.append(sum / Float(end - start))
                start = end
            }
        }
        self.power = power
    }

    /// Loudness in dB between two times: -180 for silence or out of range.
    public func level(from start: Double, to end: Double) -> Double {
        let first = max(0, Int(start / Self.frameSeconds))
        let last = min(power.count, Int((end / Self.frameSeconds).rounded(.up)))
        guard last > first else { return -180 }
        let mean = power[first..<last].reduce(0, +) / Float(last - first)
        return 10 * log10(max(Double(mean), 1e-18))
    }
}
