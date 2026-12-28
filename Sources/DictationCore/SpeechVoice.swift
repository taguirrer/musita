import Foundation
import NaturalLanguage

/// One of the voices macOS has, and which of them reads a text aloud.
public struct SpeechVoice: Equatable, Sendable {
    /// macOS's identifier ("com.apple.voice.compact.es-ES.Monica").
    public let id: String
    public let name: String
    /// Language and region ("es-ES").
    public let language: String
    /// 1 for the voices macOS comes with, 2 (enhanced) and 3 (premium) for those the user downloads.
    public let quality: Int
    /// Whether it is the one macOS itself would use for its language.
    public let isDefault: Bool

    public init(id: String, name: String, language: String, quality: Int, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
        self.isDefault = isDefault
    }

    /// The best voice for a text: its language's, or the app's when macOS has none for it. Best
    /// is the highest quality, then the accent the user prefers, then macOS's own choice.
    /// - Parameters:
    ///   - language: the text's language ("es"), if known.
    ///   - fallback: the language to read in otherwise: the app's.
    ///   - preferred: the user's languages, first the one they like best ("es-ES").
    public static func choose(from voices: [SpeechVoice], language: String?, fallback: String, preferred: [String] = []) -> SpeechVoice? {
        for wanted in [language, fallback].compactMap({ $0 }) {
            let code = Self.code(wanted)
            let spoken = voices.filter { Self.code($0.language) == code }
            // The toy voices, only when there is nothing else.
            let candidates = spoken.contains { !$0.isToy } ? spoken.filter { !$0.isToy } : spoken
            let regions = regions(for: wanted, preferred: preferred)
            func rank(_ voice: SpeechVoice) -> (Int, Int, Int, String) {
                (-voice.quality, regions.firstIndex(of: Self.region(voice.language)) ?? regions.count, voice.isDefault ? 0 : 1, voice.id)
            }
            if let best = candidates.min(by: { rank($0) < rank($1) }) { return best }
        }
        return nil
    }

    /// The language `text` is in, or nil when it is too short or mixed to say.
    public static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.5 else { return nil }
        return language.rawValue
    }

    /// The robotic families: the 1980s voices, the singing ones, and Eloquence's.
    var isToy: Bool {
        id.hasPrefix("com.apple.speech.synthesis.voice.") || id.hasPrefix("com.apple.eloquence.")
    }

    /// The user's accents of `language`, then the most common one ("en" is read as in the US).
    private static func regions(for language: String, preferred: [String]) -> [String] {
        (preferred.filter { code($0) == code(language) } + [language]).map(region)
    }

    private static func code(_ language: String) -> String {
        Locale.Language(identifier: language).languageCode?.identifier ?? language
    }

    private static func region(_ language: String) -> String {
        Locale.Language(identifier: Locale.Language(identifier: language).maximalIdentifier).region?.identifier ?? ""
    }
}
