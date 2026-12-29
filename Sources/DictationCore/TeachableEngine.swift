import Foundation

/// The engines that can be taught the user's voice (`NightTraining` in the app), and what differs
/// between them. The names are also those of their folders and of their programs in
/// `training/night`.
public enum TeachableEngine: String, Codable, CaseIterable {
    case cohere, whisper

    /// The one a model file belongs to. Of Whisper's only large-v3-turbo as it is published:
    /// large-v3 doesn't fit in the memory there is, and the light ones aren't dictated with.
    public init?(modelFile: String) {
        if modelFile.hasPrefix("cohere-transcribe"), modelFile.hasSuffix(".gguf") {
            self = .cohere
        } else if modelFile == "ggml-large-v3-turbo.bin" {
            self = .whisper
        } else {
            return nil
        }
    }

    /// The languages the exam can tell the model hasn't got worse at, so the only ones it is
    /// taught in. Cohere Transcribe has no Catalan.
    public var languages: [String] {
        switch self {
        case .cohere: return ["es", "en"]
        case .whisper: return ["es", "en", "ca"]
        }
    }

    /// What the engine takes while loaded, which training can use once it is let go of.
    public var memory: Int64 {
        switch self {
        case .cohere: return 2_500_000_000
        case .whisper: return 1_800_000_000
        }
    }
}
