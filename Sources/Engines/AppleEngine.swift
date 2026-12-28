import AVFoundation
import DictationCore
import Foundation
#if canImport(FoundationModels)  // the macOS 26 SDK
import Speech
#endif

/// The speech model that comes with macOS 26, on this Mac: what lets someone dictate before
/// downloading anything. On 200 Spanish clips it got 10.2 % of the words wrong, between Cohere
/// Transcribe (9.1 %) and Whisper turbo (10.7 %), and was the fastest of the three.
///
/// It has to be told the language, so with none chosen it goes by the Mac's. macOS keeps a file
/// per language: the Mac's own is usually there, and any other is fetched from Apple by macOS
/// when the engine loads.
public final class AppleEngine: Transcriber {
    public let name = "Apple"
    public let usesVocabulary = false

    /// Silence put around the audio, in seconds. Without it a lone "sí" came back empty and the
    /// last full stop was often missing.
    private static let margin = 0.5

    /// The one it was made for; nil goes by the Mac's.
    public let language: String?

    /// - Parameter language: the one chosen in Settings, fetched while loading if it isn't here.
    public init(language: String?) { self.language = language }

    /// Whether this Mac has it.
    public static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SpeechTranscriber.isAvailable }
        #endif
        return false
    }

    /// Whether it knows the language to dictate in: the chosen one, or one the Mac is set to.
    public static func suits(language: String?, preferred: [String] = Locale.preferredLanguages) -> Bool {
        isAvailable && !candidates(language, preferred: preferred).isEmpty
    }

    /// The languages of `LanguageGuard.offered` it writes. Not Catalan.
    static let languages: Set<String> = ["es", "en", "fr", "de", "it", "pt"]

    /// The locales to try, most wanted first: the Mac's own variety of the language, as in
    /// "es-MX", before the language alone.
    static func candidates(_ language: String?, preferred: [String]) -> [String] {
        func code(_ identifier: String) -> String { String(identifier.prefix { $0.isLetter }).lowercased() }
        let known = preferred.filter { languages.contains(code($0)) }
        guard let language else { return known }
        guard languages.contains(language) else { return [] }
        return known.filter { code($0) == language } + [language]
    }

    public func load() throws {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let language = language
            return try Self.wait {
                // On a second of silence, or the first dictation would wait for the model.
                _ = try await Self.hear([Float](repeating: 0, count: Audio.sampleRate), locale: Self.locale(for: language), timings: false)
            }
        }
        #endif
        throw Self.missing
    }

    public func hear(_ samples: [Float], language: String?, vocabulary: [String], timings: Bool) throws -> Heard {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard !samples.isEmpty else { return Heard(text: "") }
            let language = language ?? self.language
            return try Self.wait { try await Self.hear(samples, locale: Self.locale(for: language), timings: timings) }
        }
        #endif
        throw Self.missing
    }

    /// macOS holds the model and lets go of it by itself.
    public func unload() {}

    private static var missing: EngineError {
        EngineError(tr("El motor de Apple necesita macOS 26", "Apple's engine needs macOS 26"))
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func transcriber(_ locale: Locale, timings: Bool = false) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: timings ? [.audioTimeRange] : [])
    }

    @available(macOS 26.0, *)
    private static func locale(for language: String?) async throws -> Locale {
        for candidate in candidates(language, preferred: Locale.preferredLanguages) {
            if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: candidate)) { return locale }
        }
        throw EngineError(tr("El motor de Apple no conoce este idioma: elige otro en Ajustes › Voz", "Apple's engine doesn't know this language: choose another in Settings › Voice"))
    }

    /// Has macOS fetch the language's file if it isn't here. Asked once per language.
    @available(macOS 26.0, *)
    private static func bring(_ locale: Locale) async throws {
        guard !lock.withLock({ here.contains(locale.identifier) }) else { return }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)]) {
                try await request.downloadAndInstall()
            }
        } catch {
            throw EngineError(tr("macOS no ha podido traer su modelo de voz para este idioma: comprueba la conexión o descarga otro motor",
                                 "macOS couldn't get its speech model for this language: check the connection or download another engine"))
        }
        lock.withLock { _ = here.insert(locale.identifier) }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var here: Set<String> = []

    @available(macOS 26.0, *)
    private static func hear(_ samples: [Float], locale: Locale, timings: Bool) async throws -> Heard {
        try await bring(locale)
        let module = transcriber(locale, timings: timings)
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let silence = [Float](repeating: 0, count: Int(margin * Double(Audio.sampleRate)))
        guard let audio = buffer(silence + samples + silence) else { throw EngineError(tr("El motor de Apple no pudo transcribir", "Apple's engine failed to transcribe")) }
        async let heard = collect(module, timings: timings, length: Audio.seconds(samples))
        let input = AsyncStream<AnalyzerInput> { $0.yield(AnalyzerInput(buffer: audio)); $0.finish() }
        if let end = try await analyzer.analyzeSequence(input) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await heard
    }

    @available(macOS 26.0, *)
    private static func collect(_ module: SpeechTranscriber, timings: Bool, length: Double) async throws -> Heard {
        var text = "", words: [TimedWord] = []
        for try await result in module.results {
            let more = String(result.text.characters)
            // Two stretches may come with no space between them.
            if let last = text.last, let first = more.first, !last.isWhitespace, first.isLetter || first.isNumber { text += " " }
            text += more
            guard timings else { continue }
            for run in result.text.runs {
                guard let range = run.audioTimeRange else { continue }
                let word = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !word.isEmpty else { continue }
                let start = min(max(0, range.start.seconds - margin), length), end = min(max(0, range.end.seconds - margin), length)
                words.append(TimedWord(text: word, start: start, end: end))
            }
        }
        // Where it isn't sure a sentence ended it writes two full stops.
        text = text.replacingOccurrences(of: #"(?<!\.)\.\.(?!\.)"#, with: ".", options: .regularExpression)
        return Heard(text: text.trimmingCharacters(in: .whitespacesAndNewlines), words: words)
    }

    /// 16 kHz mono 16-bit audio, which is what the model takes.
    private static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Audio.sampleRate), channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.int16ChannelData?[0] else { return nil }
        buffer.frameLength = buffer.frameCapacity
        for (index, sample) in samples.enumerated() { data[index] = Int16(max(-1, min(1, sample)) * 32767) }
        return buffer
    }

    private final class Box<T>: @unchecked Sendable { var result: Result<T, Error>? }

    /// Runs `work` to its end on the calling thread, which is the engine's queue and never one of
    /// Swift's own.
    @available(macOS 26.0, *)
    private static func wait<T: Sendable>(for work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
    #endif
}
