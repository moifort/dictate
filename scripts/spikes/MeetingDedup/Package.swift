// swift-tools-version: 6.2
// Spike: transcribe both tracks of a meeting-audio.swift run with Parakeet and
// drop the microphone words that repeat, at the same moment, words of the
// system track (the speakers' echo). Not part of the app.
//
//   swift run -c release --package-path scripts/spikes/MeetingDedup MeetingDedup ~/Desktop/meeting-spike/<stamp>-raw
import PackageDescription

let package = Package(
    name: "MeetingDedup",
    platforms: [.macOS("27.0")],
    dependencies: [.package(path: "../../../Packages/DictateKit")],
    targets: [
        .executableTarget(
            name: "MeetingDedup",
            dependencies: [.product(name: "DictateKit", package: "DictateKit")]
        ),
        .executableTarget(
            name: "MeetingRecord",
            dependencies: [.product(name: "DictateKit", package: "DictateKit")]
        ),
        .executableTarget(
            name: "MeetingTranscribe",
            dependencies: [.product(name: "DictateKit", package: "DictateKit")]
        ),
    ]
)
