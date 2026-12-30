// swift-tools-version: 6.0
import PackageDescription

// The program that reads aloud in the user's own voice. Apart from the app because it brings a lot
// (MLX and its models' code) that who doesn't have such a voice doesn't need: scripts/build-voice.sh
// builds it and puts it where the app looks for it. See Sources/Musita/OwnVoiceReader.swift.
let package = Package(
    name: "musita-voice",
    platforms: [.macOS("14.2")],
    dependencies: [
        .package(url: "https://github.com/Neywa-Labs/mlx-audio-swift.git", revision: "ea001a1087a813abd1d73d7267fb9f807bddb319"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.33.1"),
    ],
    targets: [
        .executableTarget(name: "musita-voice", dependencies: [
            .product(name: "MLXAudioTTS", package: "mlx-audio-swift"),
            .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
            .product(name: "MLX", package: "mlx-swift"),
        ], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
