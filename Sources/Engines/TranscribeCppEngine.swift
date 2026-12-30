import CTranscribe
import DictationCore
import Foundation

/// Cohere Transcribe through transcribe.cpp, linked into the app and running on the GPU (Metal).
///
/// transcribe.cpp is young and its C ABI changes between releases: the framework in
/// `Package.swift` and the calls here go together, and a new version means building again.
public final class TranscribeCppEngine: Transcriber {
    public let name = "Cohere Transcribe"
    public let usesVocabulary = false
    /// Languages the loaded model accepts; empty until `load` returns.
    public private(set) var languages: [String] = []

    /// The model does better on short stretches than on the longest it takes.
    private static let longestPiece = 30.0
    private static let shortestPiece = 0.3
    /// A piece that fails isn't halved below this.
    private static let shortestRetry = 6.0

    private let modelURL: URL
    private let logURL: URL
    private var model: OpaquePointer?
    private var session: OpaquePointer?

    /// - Parameter logURL: receives what transcribe.cpp says while loading, and errors. Never the text.
    public init(model: URL, logURL: URL) {
        modelURL = model
        self.logURL = logURL
    }

    deinit { unload() }

    public func load() throws {
        guard session == nil else { return }
        EngineLog.start(logURL)

        var parameters = transcribe_model_load_params()
        transcribe_model_load_params_init(&parameters)
        try check(transcribe_model_load_file(modelURL.path, &parameters, &model),
                  tr("no se pudo cargar \(modelURL.lastPathComponent)", "couldn't load \(modelURL.lastPathComponent)"))
        do {
            var options = transcribe_session_params()
            transcribe_session_params_init(&options)
            try check(transcribe_session_init(model, &options, &session),
                      tr("no se pudo preparar \(modelURL.lastPathComponent)", "couldn't set up \(modelURL.lastPathComponent)"))
            var capabilities = transcribe_capabilities()
            transcribe_capabilities_init(&capabilities)
            try check(transcribe_model_get_capabilities(model, &capabilities), tr("el modelo no dice qué idiomas conoce", "the model doesn't say what languages it knows"))
            languages = (0..<Int(capabilities.n_languages)).compactMap { index in
                capabilities.languages?[index].map { String(cString: $0) }
            }
        } catch {
            unload()
            throw error
        }
    }

    public func hear(_ samples: [Float], language: String?, vocabulary: [String], timings: Bool) throws -> Heard {
        guard session != nil else { throw EngineError(tr("Cohere Transcribe no está cargado", "Cohere Transcribe isn't loaded")) }
        if let language, !languages.isEmpty, !languages.contains(language) {
            throw EngineError(tr("Cohere Transcribe no conoce el idioma '\(language)'", "Cohere Transcribe doesn't know the language '\(language)'"))
        }
        let shortest = Int(Self.shortestPiece * Double(Audio.sampleRate))
        var texts: [String] = [], words: [TimedWord] = []
        for piece in QuietCuts.pieces(of: samples[...], longest: Self.longestPiece) where piece.count >= shortest {
            let heard = try hear(piece, language: language, timings: timings)
            if !heard.text.isEmpty { texts.append(heard.text) }
            words += heard.words
        }
        return Heard(text: texts.joined(separator: " "), words: words)
    }

    /// Cohere sometimes stops early on a piece (`TRANSCRIBE_ERR_OUTPUT_TRUNCATED`): it is cut in
    /// two and tried again.
    private func hear(_ piece: ArraySlice<Float>, language: String?, timings: Bool) throws -> Heard {
        do {
            return try run(piece, language: language, timings: timings)
        } catch {
            let seconds = Double(piece.count) / Double(Audio.sampleRate)
            guard seconds >= Self.shortestRetry else { throw error }
            let cut = QuietCuts.firstCut(in: piece, longest: seconds * 0.6)
            let start = try hear(piece[..<cut], language: language, timings: timings)
            let end = try hear(piece[cut...], language: language, timings: timings)
            return Heard(text: [start.text, end.text].filter { !$0.isEmpty }.joined(separator: " "), words: start.words + end.words)
        }
    }

    private func run(_ piece: ArraySlice<Float>, language: String?, timings: Bool) throws -> Heard {
        var parameters = transcribe_run_params()
        transcribe_run_params_init(&parameters)
        parameters.timestamps = timings ? TRANSCRIBE_TIMESTAMPS_WORD : TRANSCRIBE_TIMESTAMPS_AUTO
        let code = language.map { strdup($0) }  // must outlive the run
        defer { free(code ?? nil) }
        parameters.language = UnsafePointer(code ?? nil)

        let status = piece.withUnsafeBufferPointer { transcribe_run(session, $0.baseAddress, Int32($0.count), &parameters) }
        try check(status, tr("Cohere Transcribe no pudo transcribir", "Cohere Transcribe failed to transcribe"))

        // The strings belong to the session until the next run.
        var heard = Heard(text: Self.trimmed(transcribe_full_text(session)))
        guard timings else { return heard }
        let offset = Double(piece.startIndex) / Double(Audio.sampleRate)
        for index in 0..<transcribe_n_words(session) {
            var word = transcribe_word()
            transcribe_word_init(&word)
            guard transcribe_get_word(session, index, &word) == TRANSCRIBE_OK, let text = word.text else { continue }
            heard.words.append(TimedWord(text: String(cString: text), start: offset + Double(word.t0_ms) / 1000,
                                         end: offset + Double(word.t1_ms) / 1000))
        }
        return heard
    }

    public func unload() {
        // The model has to outlive its sessions.
        if let session { transcribe_session_free(session) }
        session = nil
        if let model { transcribe_model_free(model) }
        model = nil
        languages = []
    }

    private func check(_ status: transcribe_status, _ failure: String) throws {
        guard status != TRANSCRIBE_OK else { return }
        let reason = transcribe_status_string(Int32(status.rawValue)).map { String(cString: $0) } ?? "\(status.rawValue)"
        EngineLog.write("\(failure): \(reason)\n")
        throw EngineError("\(failure): \(reason)")
    }

    private static func trimmed(_ text: UnsafePointer<CChar>?) -> String {
        text.map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    }
}

/// Where what transcribe.cpp says goes. It takes one callback for the whole process, set before
/// any model is loaded, and calls it from any of its threads.
enum EngineLog {
    private static let lock = NSLock()
    private static var file: FileHandle?

    private static let installed: Void = transcribe_log_set({ _, message, _ in
        if let message { EngineLog.write(String(cString: message)) }
    }, nil)

    /// Starts the log over at `url`.
    static func start(_ url: URL) {
        lock.lock()
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
        lock.unlock()
        installed
    }

    /// Goes on with the log there is, or starts one at `url`.
    static func join(_ url: URL) {
        if lock.withLock({ file == nil }) { start(url) }
    }

    static func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        // Its messages come without the end of the line.
        try? file?.write(contentsOf: Data((message.hasSuffix("\n") ? message : message + "\n").utf8))
    }
}
