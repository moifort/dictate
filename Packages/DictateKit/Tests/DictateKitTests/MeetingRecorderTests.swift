import AVFoundation
import CoreAudio
import Testing

@testable import DictateKit

struct TapSamplesTests {
    /// An audio buffer list holding one interleaved buffer per entry.
    private func withList(_ buffers: [(channels: UInt32, samples: [Float])], _ body: (UnsafePointer<AudioBufferList>) -> Void) {
        let list = AudioBufferList.allocate(maximumBuffers: max(buffers.count, 1))
        list.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(buffers.count)
        let storage = buffers.map { buffer in
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: max(buffer.samples.count, 1))
            pointer.initialize(from: buffer.samples, count: buffer.samples.count)
            return pointer
        }
        defer {
            for pointer in storage { pointer.deallocate() }
            free(list.unsafeMutablePointer)
        }
        for index in buffers.indices {
            list[index] = AudioBuffer(
                mNumberChannels: buffers[index].channels,
                mDataByteSize: UInt32(buffers[index].samples.count * MemoryLayout<Float>.size),
                mData: storage[index]
            )
        }
        body(UnsafePointer(list.unsafeMutablePointer))
    }

    @Test func aSingleMonoBufferPassesThrough() {
        withList([(1, [0.1, -0.2, 0.3])]) { list in
            #expect(TapSamples.mono(from: list) == [0.1, -0.2, 0.3])
        }
    }

    /// Once something gives the output device input streams of its own, they
    /// come first in the list: the tap is the last buffer.
    @Test func theTapIsTheLastBuffer() {
        withList([(2, [9, 9, 9, 9]), (1, [0.5, 0.25])]) { list in
            #expect(TapSamples.mono(from: list) == [0.5, 0.25])
        }
    }

    @Test func interleavedChannelsAreMixedDown() {
        withList([(2, [0.2, 0.4, -1, 1])]) { list in
            let samples = TapSamples.mono(from: list)
            #expect(samples.count == 2)
            #expect(abs(samples[0] - 0.3) < 1e-6)
            #expect(samples[1] == 0)
        }
    }

    @Test func anEmptyListGivesNothing() {
        withList([]) { list in
            #expect(TapSamples.mono(from: list).isEmpty)
        }
    }
}

struct MeetingTrackWriterTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "meeting-track-\(UUID().uuidString).caf")
    }

    private func buffer(seconds: Double, sampleRate: Double, value: Float) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try #require(buffer.floatChannelData)[0]
        for frame in 0..<Int(frames) { channel[frame] = value * sin(Float(frame) * 0.05) }
        return buffer
    }

    /// An hour of 48 kHz float would be 690 MB a track: the file holds what
    /// Parakeet reads, 16 kHz mono 16-bit.
    @Test func writesSixteenKilohertzMonoSixteenBit() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MeetingTrackWriter(url: url)
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5))
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5))
        writer.close()

        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.sampleRate == 16_000)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
        #expect(abs(Double(file.length) / 16_000 - 2) < 0.05)
    }

    /// The tap and the microphone need not run at the same rate.
    @Test func acceptsAnyInputRate() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MeetingTrackWriter(url: url)
        writer.write(try buffer(seconds: 1, sampleRate: 44_100, value: 0.5))
        writer.close()

        let samples = try AudioResampler.samples(fromFile: url)
        #expect(abs(Double(samples.count) / 16_000 - 1) < 0.05)
        #expect(samples.contains { abs($0) > 0.4 })
    }

    /// The tap delivers nothing while no app plays: the silence is written
    /// so that both tracks keep the same timeline.
    @Test func aGapBeforeABufferBecomesSilence() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MeetingTrackWriter(url: url)
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5), at: 0)
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5), at: 3)
        writer.close()

        let samples = try AudioResampler.samples(fromFile: url)
        #expect(abs(Double(samples.count) / 16_000 - 4) < 0.05)
        let gap = samples[Int(1.2 * 16_000)..<Int(2.8 * 16_000)]
        #expect(gap.allSatisfy { $0 == 0 })
        #expect(samples[Int(3.5 * 16_000)...].contains { abs($0) > 0.4 })
    }

    /// Buffer times jitter by a few milliseconds: no silence for that.
    @Test func jitterIsNotAGap() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MeetingTrackWriter(url: url)
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5), at: 0)
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5), at: 1.01)
        writer.close()

        #expect(abs(Double(try AVAudioFile(forReading: url).length) / 16_000 - 2) < 0.005)
    }

    /// Silence at the end too, when the call goes quiet before the stop.
    @Test func closingPadsToTheEnd() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MeetingTrackWriter(url: url)
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5), at: 0)
        writer.close(padTo: 5)

        #expect(abs(Double(try AVAudioFile(forReading: url).length) / 16_000 - 5) < 0.05)
    }

    @Test func writesNothingOnceClosed() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MeetingTrackWriter(url: url)
        writer.close()
        writer.write(try buffer(seconds: 1, sampleRate: 48_000, value: 0.5))

        #expect(try AVAudioFile(forReading: url).length == 0)
    }
}
