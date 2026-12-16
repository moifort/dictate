import DictateKit
import Foundation
import Testing

@testable import Dictate

@MainActor
final class FakeMeetingRecorder: MeetingCapturing {
    var failure: Error?
    private(set) var folders: [URL] = []
    private(set) var isRecording = false
    /// Holds `start` until released, to look at the controller meanwhile.
    var gate: CheckedContinuation<Void, Never>?
    var holdsStart = false

    func start(in folder: URL) async throws {
        if holdsStart { await withCheckedContinuation { gate = $0 } }
        if let failure { throw failure }
        folders.append(folder)
        isRecording = true
    }

    func stop() -> MeetingRecording? {
        guard isRecording, let folder = folders.last else { return nil }
        isRecording = false
        return MeetingRecording(
            folder: folder, microphone: folder.appending(path: "microphone.caf"),
            system: folder.appending(path: "system.caf"), duration: .seconds(42)
        )
    }

    func releaseStart() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
struct MeetingControllerTests {
    private let folder = URL(filePath: "/tmp/meetings/2026-12-16 12-00-00", directoryHint: .isDirectory)
    private let startDate = Date(timeIntervalSince1970: 1_000_000)

    private func makeController(_ recorder: FakeMeetingRecorder) -> MeetingController {
        MeetingController(recorder: recorder, folder: { [folder] in folder }, now: { [startDate] in startDate })
    }

    @Test func startRecordsIntoANewFolder() async {
        let recorder = FakeMeetingRecorder()
        let controller = makeController(recorder)

        controller.start()
        #expect(controller.phase == .starting)
        await controller.waitUntilStarted()

        #expect(controller.phase == .recording(since: startDate))
        #expect(controller.isActive)
        #expect(recorder.folders == [folder])
    }

    @Test func stopHandsOverTheRecording() async {
        let recorder = FakeMeetingRecorder()
        let controller = makeController(recorder)
        var finished: [MeetingRecording] = []
        controller.onFinished = { finished.append($0) }
        controller.start()
        await controller.waitUntilStarted()

        controller.stop()

        #expect(controller.phase == .idle)
        #expect(!recorder.isRecording)
        #expect(finished.map(\.folder) == [folder])
        #expect(controller.lastRecording?.duration == .seconds(42))
    }

    @Test func aFailedStartSaysWhy() async {
        let recorder = FakeMeetingRecorder()
        recorder.failure = MeetingRecorder.RecorderError.systemAudioUnavailable(-1)
        let controller = makeController(recorder)

        controller.start()
        await controller.waitUntilStarted()

        #expect(controller.phase == .idle)
        #expect(controller.lastError == MeetingRecorder.RecorderError.systemAudioUnavailable(-1).localizedDescription)
    }

    /// A click on stop while the sources still open must not leave them recording.
    @Test(.timeLimit(.minutes(1)))
    func aStopWhileStartingStopsOnceStarted() async throws {
        let recorder = FakeMeetingRecorder()
        recorder.holdsStart = true
        let controller = makeController(recorder)
        controller.start()
        while recorder.gate == nil { await Task.yield() }

        controller.stop()
        recorder.releaseStart()
        await controller.waitUntilStarted()

        #expect(controller.phase == .idle)
        #expect(!recorder.isRecording)
        #expect(controller.lastRecording != nil)
    }

    @Test func aSecondStartIsIgnored() async {
        let recorder = FakeMeetingRecorder()
        let controller = makeController(recorder)
        controller.start()
        await controller.waitUntilStarted()

        controller.start()
        await controller.waitUntilStarted()

        #expect(recorder.folders.count == 1)
    }

    @Test func foldersAreNamedAfterTheStart() {
        let base = URL(filePath: "/base", directoryHint: .isDirectory)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 9, minute: 5, second: 7))!

        let folder = MeetingController.folder(in: base, startingAt: date, timeZone: calendar.timeZone)

        #expect(folder.lastPathComponent == "2026-12-16 09-05-07")
    }
}
