// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LiveTranscriptMac",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "LiveTranscriptMac", targets: ["LiveTranscriptMac"])],
    targets: [
        .target(name: "TranscriptCore"),
        .executableTarget(name: "LiveTranscriptMac", dependencies: ["TranscriptCore"]),
        .testTarget(name: "TranscriptCoreTests", dependencies: ["TranscriptCore"])
    ]
)
