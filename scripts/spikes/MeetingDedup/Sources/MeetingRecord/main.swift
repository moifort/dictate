// Records a call with DictateKit's MeetingRecorder, for `seconds`, into
// ~/Desktop/meeting-spike/<stamp>-recorder, ready for MeetingDedup.
import DictateKit
import Foundation

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 20 : 20
let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
let folder = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Desktop/meeting-spike/\(stamp)-recorder", directoryHint: .isDirectory)

let recorder = await MeetingRecorder()
try await recorder.start(in: folder)
print("recording \(Int(seconds)) s into \(folder.path)")
try await Task.sleep(for: .seconds(seconds))
if let recording = await recorder.stop() {
    print("done in \(recording.duration)")
}
