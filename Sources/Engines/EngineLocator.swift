import DictationCore
import Foundation

/// Finds the models on this Mac. The engines themselves are inside the app.
public enum EngineLocator {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let environment = ProcessInfo.processInfo.environment

    public static let supportFolder = home.appendingPathComponent("Library/Application Support/Musita")

    // MARK: Cohere Transcribe (transcribe.cpp)

    /// A folder whose `models/` may hold the Cohere Transcribe model, besides the app's own:
    /// where `scripts/download-cohere.sh` puts it.
    /// Override with `defaults write io.github.taguirrer.musita asrHome <path>` or `MUSITA_ASR_HOME`.
    public static var asrHome: URL {
        if let path = environment["MUSITA_ASR_HOME"] ?? UserDefaults.standard.string(forKey: "asrHome") {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return home.appendingPathComponent(".local/share/asr")
    }

    /// Folders searched for the Cohere Transcribe model, the app's own first (where downloads go).
    /// `MUSITA_ASR_HOME` and `MUSITA_MODELS` each replace them all.
    public static var cohereFolders: [URL] {
        if environment["MUSITA_ASR_HOME"] == nil, environment["MUSITA_MODELS"] != nil { return [modelsFolder] }
        let shared = asrHome.appendingPathComponent("models")
        return environment["MUSITA_ASR_HOME"] == nil ? [modelsFolder, shared] : [shared]
    }

    /// The Cohere Transcribe model to dictate with: the one trained on the user's voice if there
    /// is one, otherwise the one it is made from. Or why there is none.
    public static func cohereModel() -> Result<URL, EngineError> {
        originalCohereModel().map { tunedModel(of: $0) ?? $0 }
    }

    /// What learning the user's voice needs and leaves: see `TrainingPieces` in the app.
    public static let trainingFolder = supportFolder.appendingPathComponent("Training")

    /// Where the user's own version of the model `original` goes. It has its name, so another
    /// original, of a later version, isn't taken for it.
    public static func tunedPlace(of original: URL) -> URL {
        trainingFolder.appendingPathComponent("Mine").appendingPathComponent(original.lastPathComponent)
    }

    /// The user's own model didn't load: the original is used until the app opens again.
    public static var leavesTunedAside = false

    /// Nil also when `MUSITA_ASR_HOME` or `MUSITA_MODELS` say which model to use.
    public static func tunedModel(of original: URL) -> URL? {
        guard !leavesTunedAside, environment["MUSITA_ASR_HOME"] == nil, environment["MUSITA_MODELS"] == nil else { return nil }
        let tuned = tunedPlace(of: original)
        return FileManager.default.fileExists(atPath: tuned.path) ? tuned : nil
    }

    /// The newest Cohere Transcribe model as it was downloaded, or why there is none.
    public static func originalCohereModel() -> Result<URL, EngineError> {
        let model = cohereFolders.flatMap(contents(of:))
            .filter { $0.lastPathComponent.hasPrefix("cohere-transcribe") && $0.pathExtension == "gguf" }
            .max { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        guard let model else {
            return .failure(EngineError(tr("falta el modelo de Cohere Transcribe: descárgalo desde Musita", "the Cohere Transcribe model is missing: download it from Musita")))
        }
        return .success(model)
    }

    /// The model that tells people apart (`SpeakerEngine`). By its exact name: the same model is
    /// also published in a format transcribe.cpp doesn't read.
    public static func speakerModel() -> URL? {
        cohereFolders.map { $0.appendingPathComponent(ModelCatalog.speakers.file) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Whisper (whisper.cpp)

    /// Folders searched for `ggml-*.bin` models, the app's own first (where downloads go).
    /// `MUSITA_MODELS` replaces them all with one folder, to try downloads without touching these.
    public static var whisperFolders: [URL] {
        if let path = environment["MUSITA_MODELS"] { return [URL(fileURLWithPath: (path as NSString).expandingTildeInPath)] }
        return [supportFolder.appendingPathComponent("Models"), home.appendingPathComponent(".local/share/whisper")]
    }

    /// Where the app downloads its models.
    public static var modelsFolder: URL { whisperFolders[0] }

    /// Whisper models on disk. The first one is the default: turbo when there is one, because
    /// dictation wants the answer fast.
    public static func whisperModels() -> [URL] {
        let models = whisperFolders.flatMap(contents(of:)).filter {
            let name = $0.lastPathComponent
            return name.hasPrefix("ggml-") && name.hasSuffix(".bin") && !name.contains("silero")
        }
        return models.sorted { rank($0) < rank($1) }
    }

    /// The light model the live preview runs on, a word or two behind the voice: the smallest
    /// of tiny, base and small on disk. Nil when there is none (the big ones are too slow to
    /// keep up). Turning live words on downloads base (`ModelCatalog.preview`).
    public static func previewModel() -> URL? {
        let light = ["tiny", "base", "small"]
        return whisperModels()
            .compactMap { model -> (Int, URL)? in
                let name = model.lastPathComponent
                guard let index = light.firstIndex(where: { name.hasPrefix("ggml-\($0)") }) else { return nil }
                return (index, model)
            }
            .min { $0.0 < $1.0 }?.1
    }

    /// The model that settles doubtful names: turbo, or large-v3 without it. The light ones hear
    /// names too badly. Nil when there is none.
    public static func namesModel() -> URL? {
        whisperModels().first { rank($0) < 2 }
    }

    private static func rank(_ model: URL) -> Int {
        let name = model.lastPathComponent
        return name.contains("turbo") ? 0 : name.contains("large") ? 1 : 2
    }

    /// Silero voice-activity model: with it, Whisper skips the silent stretches it would
    /// otherwise fill with invented text.
    public static func vadModel() -> URL? {
        whisperFolders.flatMap(contents(of:)).first {
            $0.lastPathComponent.hasPrefix("ggml-silero") && $0.pathExtension == "bin"
        }
    }

    private static func contents(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
