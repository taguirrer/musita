import DictationCore
import Foundation

/// Which engine to dictate with.
public enum EngineChoice: String, CaseIterable {
    /// Cohere Transcribe when its model is here, otherwise Whisper, and with neither, Apple's.
    case automatic
    case cohere
    case whisper
    /// The model that comes with macOS 26: nothing to download.
    case apple

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .cohere: return "Cohere Transcribe (transcribe.cpp)"
        case .whisper: return "Whisper (whisper.cpp)"
        case .apple: return "Apple (macOS)"
        }
    }

    /// Builds the engine, not yet loaded.
    /// - Parameters:
    ///   - whisperModel: file name of the Whisper model to use; nil or unknown picks the default.
    ///   - language: the one chosen to dictate in, which Apple's engine gets ready for.
    ///   - logURL: where transcribe.cpp's messages go.
    public func make(whisperModel: String? = nil, language: String? = nil, logURL: URL) throws -> Transcriber {
        switch self {
        case .cohere:
            return TranscribeCppEngine(model: try EngineLocator.cohereModel().get(), logURL: logURL)
        case .whisper:
            guard let model = Self.whisper(whisperModel) else {
                throw EngineError(tr("no hay ningún modelo para transcribir: descárgalo desde Musita", "there is no model to transcribe with: download one from Musita"))
            }
            return WhisperEngine(model: EngineLocator.tunedModel(of: model) ?? model, vadModel: EngineLocator.vadModel())
        case .apple:
            return AppleEngine(language: language)
        case .automatic:
            if case let .success(model) = EngineLocator.cohereModel() {
                return TranscribeCppEngine(model: model, logURL: logURL)
            }
            if EngineLocator.whisperModels().isEmpty, AppleEngine.suits(language: language) { return AppleEngine(language: language) }
            return try EngineChoice.whisper.make(whisperModel: whisperModel, logURL: logURL)
        }
    }

    /// The downloaded model `make` would load, or its version trained on the user's voice. Nil if
    /// there is none, or it is Apple's.
    public func original(whisperModel: String?) -> URL? {
        switch self {
        case .cohere: return EngineLocator.original(of: .cohere)
        case .whisper: return Self.whisper(whisperModel)
        case .automatic: return EngineChoice.cohere.original(whisperModel: nil) ?? Self.whisper(whisperModel)
        case .apple: return nil
        }
    }

    private static func whisper(_ name: String?) -> URL? {
        let models = EngineLocator.whisperModels()
        return models.first { $0.lastPathComponent == name } ?? models.first
    }
}
