import DictateKit
import Foundation

/// 16-bit PCM WAV, mono: what every audio tool and speech model reads.
nonisolated enum WAVFile {
    static func data(samples: [Float], sampleRate: Int = AudioAnalysis.sampleRate) -> Data {
        let bytesPerSample = 2
        let payload = samples.count * bytesPerSample
        var data = Data(capacity: 44 + payload)
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + payload), to: &data)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16), to: &data)  // fmt chunk size
        append(UInt16(1), to: &data)  // PCM
        append(UInt16(1), to: &data)  // mono
        append(UInt32(sampleRate), to: &data)
        append(UInt32(sampleRate * bytesPerSample), to: &data)  // byte rate
        append(UInt16(bytesPerSample), to: &data)  // block align
        append(UInt16(16), to: &data)  // bits per sample
        data.append(contentsOf: "data".utf8)
        append(UInt32(payload), to: &data)
        let headerSize = data.count
        data.count = headerSize + payload
        data.withUnsafeMutableBytes { raw in
            let dst = raw.baseAddress!.advanced(by: headerSize).assumingMemoryBound(to: Int16.self)
            let scale = Float(Int16.max)
            samples.withUnsafeBufferPointer { src in
                for index in 0..<src.count {
                    dst[index] = Int16(max(-1, min(1, src[index])) * scale).littleEndian
                }
            }
        }
        return data
    }

    /// The samples of a file written by `data(samples:)`, nil for anything else.
    static func samples(from data: Data) -> [Float]? {
        guard data.count >= 44 else { return nil }
        return data.withUnsafeBytes { raw -> [Float]? in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes[0..<4].elementsEqual("RIFF".utf8),
                bytes[8..<16].elementsEqual("WAVEfmt ".utf8)
            else { return nil }
            let count = (bytes.count - 44) / 2
            let scale = Float(Int16.max)
            return [Float](unsafeUninitializedCapacity: count) { out, initialized in
                for index in 0..<count {
                    let offset = 44 + index * 2
                    let sample = Int16(bitPattern: UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8))
                    out[index] = Float(sample) / scale
                }
                initialized = count
            }
        }
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}
