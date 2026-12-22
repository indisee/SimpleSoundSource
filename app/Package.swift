// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SimpleSoundSource",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "SSSCore"),
        .target(name: "SSSAudio", dependencies: ["SSSCore"]),
        .executableTarget(name: "SimpleSoundSource", dependencies: ["SSSCore", "SSSAudio"]),
        .testTarget(name: "SSSCoreTests", dependencies: ["SSSCore"]),
        .testTarget(name: "SSSAudioTests", dependencies: ["SSSCore", "SSSAudio"]),
        .testTarget(name: "SimpleSoundSourceTests", dependencies: ["SimpleSoundSource", "SSSCore", "SSSAudio"]),
    ]
)
