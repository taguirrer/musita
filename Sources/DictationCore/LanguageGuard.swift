import Foundation

/// Keeps a transcription in a language the user speaks. Left to detect the language, a speech
/// model given a sound too short to tell ("eh", a breath, half a word) can settle on any of the
/// languages it knows: Cohere Transcribe hears a Spanish "eh" as Japanese "え?" and writes it in
/// kana. The engines don't say which language they detected, so the text is judged by its
/// writing system: text written in a script none of the user's languages use is heard again in
/// the user's language, and dropped if it still is.
public struct LanguageGuard: Equatable {
    /// The languages the app lets the user pick in Settings. All are written in Latin script.
    public static let offered = ["es", "en", "ca", "fr", "de", "it", "pt"]
    /// The languages both engines know, to hear a piece again in. Cohere Transcribe has no Catalan.
    static let retryable = ["es", "en", "fr", "de", "it", "pt"]

    /// The language asked of the engine: nil to detect it.
    public let language: String?
    /// The language to ask for when the first answer is in a foreign script; nil to just drop it.
    public let retry: String?
    let scripts: Set<Script>

    /// - Parameters:
    ///   - language: the language chosen in Settings, or nil to detect it.
    ///   - preferred: the Mac's preferred languages (`Locale.preferredLanguages`), most wanted
    ///     first. With no language chosen, the first the engines know is the one to retry in.
    public init(language: String?, preferred: [String]) {
        self.language = language
        if let language {
            // Asked for already: asking again would give the same answer.
            retry = nil
            scripts = Self.scripts(of: language)
        } else {
            let codes = preferred.map { String($0.prefix { $0.isLetter }).lowercased() }
            retry = codes.first { Self.retryable.contains($0) } ?? "en"
            scripts = Self.offered.reduce(into: []) { $0.formUnion(Self.scripts(of: $1)) }
        }
    }

    /// Whether `text` is written in the user's languages' script: most of its letters are.
    /// Text with no letters (digits, punctuation, nothing) fits.
    public func fits(_ text: String) -> Bool {
        var letters = 0, foreign = 0
        for character in text where character.isLetter {
            letters += 1
            guard let scalar = character.unicodeScalars.first else { continue }
            if !scripts.contains(Script(scalar)) { foreign += 1 }
        }
        return foreign * 2 < letters || letters == 0
    }

    /// The text of a piece, heard by `run` (given the language to ask for), and heard again in
    /// the user's language if the first answer is in a foreign script. "" when both are.
    /// - Parameter likely: the language to ask for when none was chosen.
    public func transcribe(likely: String? = nil, _ run: (String?) throws -> String) rethrows -> String {
        let text = try run(language ?? likely)
        if fits(text) { return text }
        guard let retry else { return "" }
        let again = try run(retry)
        return fits(again) ? again : ""
    }

    /// Writing systems, as far as telling the engines' languages apart needs.
    enum Script: Hashable {
        case latin, greek, cyrillic, hebrew, arabic, kana, han, hangul, other

        init(_ scalar: Unicode.Scalar) {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xAA, 0xBA, 0xC0...0x24F, 0x1E00...0x1EFF, 0x2C60...0x2C7F,
                 0xA720...0xA7FF, 0xFF21...0xFF3A, 0xFF41...0xFF5A:
                self = .latin
            case 0x370...0x3FF, 0x1F00...0x1FFF: self = .greek
            case 0x400...0x52F: self = .cyrillic
            case 0x590...0x5FF: self = .hebrew
            case 0x600...0x6FF, 0x750...0x77F, 0xFB50...0xFDFF, 0xFE70...0xFEFF: self = .arabic
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: self = .kana
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FFFF: self = .han
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: self = .hangul
            default: self = .other
            }
        }
    }

    static func scripts(of language: String) -> Set<Script> {
        switch language {
        case "ja": [.kana, .han]
        case "zh": [.han]
        case "ko": [.hangul, .han]
        case "el": [.greek]
        case "ru", "uk", "bg", "sr": [.cyrillic]
        case "he": [.hebrew]
        case "ar", "fa": [.arabic]
        default: [.latin]
        }
    }
}
