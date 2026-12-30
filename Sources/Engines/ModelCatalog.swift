import DictationCore
import Foundation

/// A model file the app can fetch by itself, into `EngineLocator.modelsFolder`.
public struct DownloadableModel: Hashable, Identifiable {
    /// The file name on disk, which is also what identifies it.
    public let file: String
    /// "large-v3-turbo", "base"…
    public let title: String
    public let url: URL
    /// Its exact size.
    public let bytes: Int64
    /// The checksum of the file at `url`.
    public let sha256: String

    public var id: String { file }
}

/// The models Musita knows how to download, all from Hugging Face: each from a fixed revision of
/// its repository, checked against the checksum noted here.
///
/// - The **base** ones are what the chosen engine needs to dictate at all: the user picks one the
///   first time (`WelcomeView`).
/// - The **extras** belong to a feature (live words, telling speakers apart, a bigger Whisper): they are fetched when the
///   user turns that feature on, and it only turns on once they are here.
public enum ModelCatalog {
    private static func file(_ file: String, title: String, from repository: String, at revision: String,
                             bytes: Int64, sha256: String) -> DownloadableModel {
        DownloadableModel(file: file, title: title,
                          url: URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file)")!,
                          bytes: bytes, sha256: sha256)
    }

    private static func whisper(_ name: String, bytes: Int64, sha256: String) -> DownloadableModel {
        file("ggml-\(name).bin", title: name, from: "ggerganov/whisper.cpp", at: "5359861c739e955e79d9a303bcbc70fb988958b1",
             bytes: bytes, sha256: sha256)
    }

    /// Cohere Transcribe 2.0, the default engine's model.
    public static let cohere = file(
        "cohere-transcribe-2.0-Q8_0.gguf", title: "Cohere Transcribe",
        from: "handy-computer/cohere-transcribe-2.0-gguf", at: "c5ee570b152bafdede71a08da15a10526d889209",
        bytes: 2_352_361_856, sha256: "5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca")
    /// The Whisper model to dictate with when there is none: fast, and close to large-v3.
    public static let turbo = whisper("large-v3-turbo", bytes: 1_624_555_275,
                                      sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69")
    /// More accurate than turbo, twice the size and slower.
    public static let large = whisper("large-v3", bytes: 3_095_033_483,
                                      sha256: "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2")
    /// The light model the live words run on.
    public static let preview = whisper("base", bytes: 147_951_465,
                                        sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe")
    /// Silero voice activity: sounds without a voice don't reach the engine, which would invent
    /// text for them, and Whisper skips silences.
    public static let vad = file(
        "ggml-silero-v6.2.0.bin", title: "Silero VAD", from: "ggml-org/whisper-vad", at: "9ffd54a1e1ee413ddf265af9913beaf518d1639b",
        bytes: 885_098, sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987")

    /// Nemotron 3 Diarization, which tells the people in a meeting apart (`SpeakerEngine`).
    public static let speakers = file(
        "Nemotron-3-Diarization-Q8_0.gguf", title: "Nemotron 3 Diarization",
        from: "handy-computer/Nemotron-3-Diarization-gguf", at: "dfb4385f5adcd8a108821404b787dbf3835b4590",
        bytes: 108_664_384, sha256: "8bb6dbb3de10c94f2b413e83e0219f6a7c4a86e3a9be3074e2b46e17b9770028")

    /// The Whisper models offered as the main one, in the order the menu lists them.
    public static let mainWhisper = [turbo, large]

    public static func model(file: String) -> DownloadableModel? {
        ([cohere, vad, preview, speakers] + mainWhisper).first { $0.file == file }
    }

    /// Whether the file is in one of the folders Musita reads models from.
    public static func isInstalled(_ model: DownloadableModel) -> Bool {
        (EngineLocator.whisperFolders + EngineLocator.cohereFolders).contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(model.file).path)
        }
    }

    /// The engine to start with on this Mac: Apple's where there is one, as it is already here;
    /// Whisper, the smaller download, where Cohere Transcribe would fill the disk.
    public static func recommended(machine: MachineProfile = .current, spare: SpareRoom? = nil,
                                   language: String? = Locale.preferredLanguages.first) -> EngineChoice {
        if AppleEngine.suits(language: nil, preferred: language.map { [$0] } ?? []) { return .apple }
        if let disk = spare?.diskBytes, disk < cohere.bytes + 10_000_000_000 { return .whisper }
        return toDownload(machine: machine, language: language)
    }

    /// The better of the two engines that are downloaded, for this Mac: `.cohere` or `.whisper`.
    static func toDownload(machine: MachineProfile = .current, language: String? = Locale.preferredLanguages.first) -> EngineChoice {
        machine.suitsCohere(language: language) ? .cohere : .whisper
    }

    /// What `choice` still needs before it can load: nothing when it is ready.
    /// - Parameter language: the one chosen to dictate in; nil when none is.
    public static func missing(for choice: EngineChoice, language: String? = nil) -> [DownloadableModel] {
        switch choice {
        case .cohere:
            if case .success = EngineLocator.cohereModel() { return [] }
            // The voice-activity model is small, so it comes along; on its own it isn't worth
            // waiting for (`DictationController` fetches it in the background).
            return EngineLocator.vadModel() == nil ? [cohere, vad] : [cohere]
        case .automatic:
            // Whichever engine is here will do; with none, the one that suits this Mac.
            if missing(for: .cohere).isEmpty || missing(for: .whisper).isEmpty || AppleEngine.suits(language: language) { return [] }
            return missing(for: toDownload())
        case .whisper:
            // A chosen model that is gone falls back to another one on disk.
            guard EngineLocator.whisperModels().isEmpty else { return [] }
            return EngineLocator.vadModel() == nil ? [turbo, vad] : [turbo]
        case .apple:
            return []
        }
    }
}
