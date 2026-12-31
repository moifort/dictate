import AVFoundation
import Testing
import os

@testable import DictateKit

/// A device whose close hangs, as Core Audio's sometimes does, until `release`.
nonisolated private final class WedgedCapture: MicrophoneCapture {
    private let gate = DispatchSemaphore(value: 0)
    private let closed = OSAllocatedUnfairLock(initialState: false)

    var isClosed: Bool { closed.withLock { $0 } }

    func stop() {
        // Bounded, so that a recorder waiting for it fails the test instead of hanging it.
        _ = gate.wait(timeout: .now() + 5)
        closed.withLock { $0 = true }
    }

    func release() { gate.signal() }
}

struct AudioRecorderTests {
    private func makeRecorder(_ capture: WedgedCapture) -> AudioRecorder {
        AudioRecorder { onSpectrum in
            let tap = try TapProcessor(inputFormat: QueueCapture.format, onSpectrum: onSpectrum)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: QueueCapture.format, frameCapacity: 1_024))
            buffer.frameLength = 1_024
            let channel = try #require(buffer.floatChannelData)[0]
            for frame in 0..<1_024 { channel[frame] = 0.1 }
            for _ in 0..<5 { tap.consume(buffer) }
            return AudioRecorder.StartedCapture(capture: capture, tap: tap)
        }
    }

    /// The app froze for over 2 s on a key release, waiting for the microphone to close.
    @Test func stopReturnsTheAudioWithoutWaitingForTheDevice() async throws {
        let capture = WedgedCapture()
        let recorder = makeRecorder(capture)
        try await recorder.start()

        let samples = recorder.stop()

        #expect(!samples.isEmpty)
        #expect(!capture.isClosed)
        capture.release()
    }

    @Test func stopClosesTheDevice() async throws {
        let capture = WedgedCapture()
        let recorder = makeRecorder(capture)
        try await recorder.start()
        capture.release()

        _ = recorder.stop()

        for _ in 0..<500 where !capture.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(capture.isClosed)
    }
}
