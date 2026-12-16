// Runs DictateKit's MeetingTranscriber on a recorded call folder
// (microphone.caf and system.caf) and prints its timed lines.
import DictateKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    fputs("usage: MeetingTranscribe <call folder>\n", stderr)
    exit(2)
}
let folder = URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath, isDirectory: true)
let models = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Application Support/Dictate/Models", directoryHint: .isDirectory)
let transcriber = MeetingTranscriber(
    engine: ParakeetEngine(folder: models.appending(path: "parakeet-ultra", directoryHint: .isDirectory)),
    diarizer: MeetingDiarizer(folder: models.appending(path: "diarization", directoryHint: .isDirectory))
)
let recording = MeetingRecording(
    folder: folder, microphone: folder.appending(path: "microphone.caf"), system: folder.appending(path: "system.caf"),
    duration: .zero
)
let clock = ContinuousClock()
let start = clock.now
let lines = try await transcriber.lines(of: recording, language: "fr")
for line in lines {
    let speaker =
        switch line.speaker {
        case .me: "Moi"
        case .participant(let number): "Participant \(number)"
        }
    print("[\(MeetingTranscript.timestamp(line.start))] \(speaker) : \(line.text)")
}
print("(\(clock.now - start))")
