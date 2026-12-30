// swift-tools-version: 5.10
import PackageDescription

// Both engines are the frameworks their own projects publish, pinned by checksum, each with its
// ggml inside. SwiftPM downloads them on the first build (78 MB); scripts/build-app.sh puts them in
// the app, so nothing else has to be installed on the Mac.
let engines: [Target] = [
    .binaryTarget(
        name: "WhisperFramework",  // b5454 is the build of whisper.cpp 1.9.5; `import whisper`
        url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5454/whisper-b5454-xcframework.zip",
        checksum: "e57f8c48933000acabc13bb913fbe82805d483a2deff692cc6738836bd92393b"),
    .binaryTarget(
        name: "TranscribeCpp",  // `import CTranscribe`
        url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
        checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"),
]

/// Updates the app when it was downloaded rather than built here: see `ReleaseUpdater`.
let sparkle = Target.binaryTarget(
    name: "Sparkle",
    url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.2/Sparkle-for-Swift-Package-Manager.zip",
    checksum: "0510ce38ba0f7404ea1898c90eb6126990f995fca74e6d0e6145651e5896fa68")

// Where the frameworks are once inside Musita.app. SwiftPM itself adds the build folder.
let inTheApp: [LinkerSetting] = [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]

let package = Package(
    name: "Musita",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "DictationCore", targets: ["DictationCore"]),
        .executable(name: "musita-cli", targets: ["musita-cli"]),
        .executable(name: "musita-mcp", targets: ["musita-mcp"]),
        .executable(name: "Musita", targets: ["Musita"]),
    ],
    targets: engines + [
        sparkle,
        .target(name: "DictationCore"),
        .target(name: "Engines", dependencies: ["DictationCore", "WhisperFramework", "TranscribeCpp"]),
        .executableTarget(name: "musita-cli", dependencies: ["DictationCore", "Engines"]),
        .executableTarget(name: "musita-mcp", dependencies: ["DictationCore", "Engines"], linkerSettings: inTheApp),
        .executableTarget(name: "Musita", dependencies: ["DictationCore", "Engines", "Sparkle"], linkerSettings: inTheApp),
        .testTarget(name: "DictationCoreTests", dependencies: ["DictationCore"]),
    ]
)
