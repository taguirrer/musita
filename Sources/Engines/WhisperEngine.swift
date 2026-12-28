import DictationCore
import Foundation
import whisper

/// OpenAI Whisper through whisper.cpp, linked into the app and running on the GPU (Metal).
public final class WhisperEngine: Transcriber {
    public let name: String
    public let usesVocabulary = true

    private let model: URL
    private let vadModel: URL?
    private var context: OpaquePointer?

    /// - Parameter vadModel: Silero voice-activity model; without it, long silences can come
    ///   back as invented text.
    public init(model: URL, vadModel: URL?) {
        self.model = model
        self.vadModel = vadModel
        let variant = model.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "ggml-", with: "")
        name = "Whisper \(variant)"
    }

    deinit { unload() }

    public func load() throws {
        guard context == nil else { return }
        whisper_log_set({ _, _, _ in }, nil)  // otherwise it narrates every step on stderr
        var parameters = whisper_context_default_params()
        parameters.use_gpu = true
        guard let loaded = whisper_init_from_file_with_params(model.path, parameters) else {
            throw EngineError(tr("whisper.cpp no pudo cargar \(model.lastPathComponent)", "whisper.cpp couldn't load \(model.lastPathComponent)"))
        }
        context = loaded
    }

    public func hear(_ samples: [Float], language: String?, vocabulary: [String], timings: Bool) throws -> Heard {
        guard let context else { throw EngineError(tr("\(name) no está cargado", "\(name) isn't loaded")) }
        // whisper.cpp returns nothing for less than a second of audio.
        var audio = samples
        let shortest = Audio.sampleRate * 11 / 10
        if audio.count < shortest { audio += [Float](repeating: 0, count: shortest - audio.count) }

        var parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        parameters.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        parameters.print_progress = false
        parameters.print_realtime = false
        parameters.print_timestamps = false
        parameters.print_special = false
        // Whisper places its words by the times it writes among them.
        parameters.no_timestamps = !timings
        parameters.token_timestamps = timings
        parameters.no_context = true
        parameters.suppress_nst = true

        // The C strings must outlive whisper_full.
        var strings: [UnsafeMutablePointer<CChar>?] = []
        defer { strings.forEach { free($0) } }
        func cString(_ value: String) -> UnsafePointer<CChar>? {
            let copy = strdup(value)
            strings.append(copy)
            return UnsafePointer(copy)
        }
        parameters.language = cString(language ?? "auto")
        if !vocabulary.isEmpty {
            // The prompt holds about 224 tokens; past that whisper.cpp keeps only the tail.
            var prompt = ""
            for term in vocabulary where prompt.count + term.count < 600 {
                prompt += prompt.isEmpty ? term : ", \(term)"
            }
            parameters.initial_prompt = cString(prompt + ".")
        }
        if let vadModel {
            parameters.vad = true
            parameters.vad_model_path = cString(vadModel.path)
        }

        guard whisper_full(context, parameters, audio, Int32(audio.count)) == 0 else {
            throw EngineError(tr("\(name) no pudo transcribir", "\(name) failed to transcribe"))
        }
        var text = ""
        for segment in 0..<whisper_full_n_segments(context) {
            if let piece = whisper_full_get_segment_text(context, segment) { text += String(cString: piece) }
        }
        return Heard(text: text.trimmingCharacters(in: .whitespacesAndNewlines), words: timings ? words(of: context) : [])
    }

    /// The words of the last transcription. A token that starts with a space starts a word; one
    /// letter with an accent can be split between two tokens, so they are joined as bytes.
    private func words(of context: OpaquePointer) -> [TimedWord] {
        var words: [TimedWord] = []
        var bytes: [UInt8] = [], start = 0.0, end = 0.0
        func close() {
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { words.append(TimedWord(text: text, start: start, end: end)) }
            bytes = []
        }
        let firstSpecial = whisper_token_eot(context)
        for segment in 0..<whisper_full_n_segments(context) {
            for token in 0..<whisper_full_n_tokens(context, segment) {
                guard whisper_full_get_token_id(context, segment, token) < firstSpecial,
                      let piece = whisper_full_get_token_text(context, segment, token) else { continue }
                let part = UnsafeBufferPointer(start: piece, count: strlen(piece)).map(UInt8.init(bitPattern:))
                if part.first == 0x20 || bytes.isEmpty {
                    close()
                    start = Double(whisper_full_get_token_t0(context, segment, token)) / 100
                }
                bytes += part
                end = Double(whisper_full_get_token_t1(context, segment, token)) / 100
            }
            close()
        }
        return words
    }

    public func unload() {
        if let context { whisper_free(context) }
        context = nil
    }
}
