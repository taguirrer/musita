import DictationCore
import Engines
import Foundation

/// Transcribes audio files with the engine, language and dictionary chosen in the app. One at a
/// time; the results stay in memory until the assistant closes this server.
final class FileTranscriptions {
    /// One file's transcript, under way or done. Read and changed under `FileTranscriptions.lock`.
    final class Job {
        enum State { case waiting, running(Double), done(String), failed(String) }

        let id: String
        let url: URL
        let language: String?
        let key: String
        fileprivate(set) var state = State.waiting
        fileprivate(set) var seconds = 0.0
        fileprivate(set) var engine = ""

        init(id: String, url: URL, language: String?, key: String) {
            self.id = id
            self.url = url
            self.language = language
            self.key = key
        }
    }

    /// Below this RMS there is nothing to hear, as in the app.
    private static let silenceLevel: Float = 0.004
    /// How long the model stays loaded with nothing to do: it takes 2 GB the app may want.
    private static let idleSeconds = 120.0

    private let lock = NSCondition()
    private var jobs: [Job] = []
    private let queue = DispatchQueue(label: "musita.mcp.engine", qos: .userInitiated)
    // On `queue` only.
    private var engine: (choice: EngineChoice, model: String?, transcriber: Transcriber)?
    private lazy var voiceDetector = VoiceDetector.installed()
    private var lastUse = Date()

    /// The transcript of a file, started unless it was already asked for and hasn't changed since.
    func start(_ url: URL, language: String?) throws -> Job {
        // Opened here so a folder macOS keeps from the assistant is told apart from a bad file.
        do { try FileHandle(forReadingFrom: url).close() } catch { throw Problem.reading(url, error) }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let key = "\(url.path)|\(attributes[.size] ?? 0)|\(attributes[.modificationDate] ?? "")|\(language ?? "")"
        lock.lock()
        defer { lock.unlock() }
        if let known = jobs.last(where: { $0.key == key }), !known.hasFailed { return known }
        let job = Job(id: "file-\(jobs.count + 1)", url: url, language: language, key: key)
        jobs.append(job)
        queue.async { self.run(job) }
        return job
    }

    func job(_ id: String) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        return jobs.first { $0.id == id }
    }

    /// How the job stands once it ends, or after `seconds`.
    func wait(for job: Job, seconds: Double) -> (state: Job.State, seconds: Double, engine: String) {
        let deadline = Date().addingTimeInterval(seconds)
        lock.lock()
        defer { lock.unlock() }
        while !job.hasEnded, lock.wait(until: deadline) {}
        return (job.state, job.seconds, job.engine)
    }

    private func update(_ change: () -> Void) {
        lock.lock()
        change()
        lock.broadcast()
        lock.unlock()
    }

    // MARK: On the engine queue

    private func run(_ job: Job) {
        do {
            let pieces: AudioPieces
            do { pieces = try AudioPieces(job.url) } catch { throw Problem.undecodable(job.url) }
            update {
                job.seconds = pieces.seconds
                job.state = .running(0)
            }
            let engine = try loaded(for: job.language)
            update { job.engine = engine.name }
            let text = try transcribe(pieces, with: engine, language: job.language) { done in update { job.state = .running(done) } }
            update { job.state = text.isEmpty ? .failed("No speech was heard in \(job.url.lastPathComponent).") : .done(text) }
        } catch {
            // An engine that failed is loaded afresh next time.
            engine?.transcriber.unload()
            engine = nil
            update { job.state = .failed(error.localizedDescription) }
        }
        lastUse = Date()
        queue.asyncAfter(deadline: .now() + Self.idleSeconds + 1) { self.unloadIfIdle() }
    }

    private func transcribe(_ pieces: AudioPieces, with engine: Transcriber, language: String?, progress: (Double) -> Void) throws -> String {
        let dictionary = PersonalDictionary(contentsOf: AppSettings.dictionaries)
        let vocabulary = engine.usesVocabulary ? dictionary.vocabulary : []
        let guardian = LanguageGuard(language: language, preferred: Locale.preferredLanguages)
        // What is said in a recording isn't an order to Musita: "new line" stays as words.
        let cleaner = TextCleaner(removeFillers: AppSettings.cleanUp, spokenCommands: false)
        var lines: [String] = []
        func write(_ heard: String, at start: Double) {
            let text = dictionary.apply(to: cleaner.clean(heard))
            if !text.isEmpty { lines.append("[\(clock(start))] \(text)") }
        }
        // The sentence a piece leaves unfinished is heard again with the next one.
        var carry = SentenceCarry(), end = 0.0
        while let piece = try pieces.next(carried: carry.seconds) {
            let speech = SilenceTrimmer().trim(carry.audio + piece.samples)
            let start = piece.start - carry.seconds, isLast = pieces.isAtEnd
            end = piece.start + Audio.seconds(piece.samples)
            if Audio.mayHoldSpeech(speech, silenceLevel: Self.silenceLevel), voiceDetector?.mayHoldVoice(speech) ?? true {
                var words: [TimedWord] = []
                let heard = try guardian.transcribe {
                    let heard = try engine.hearAddresses(speech, language: $0, vocabulary: vocabulary, timings: !isLast)
                    words = heard.words
                    return heard.text
                }
                let kept = carry.settle(Heard(text: heard, words: heard.isEmpty ? [] : words), in: speech, isLast: isLast).heard
                write(kept.text, at: start)
            }
            progress(min(1, (piece.start + Audio.seconds(piece.samples)) / max(1, pieces.seconds)))
        }
        write(carry.text, at: end - carry.seconds)
        return lines.joined(separator: "\n")
    }

    private func loaded(for language: String?) throws -> Transcriber {
        // Cohere Transcribe has no Catalan.
        let choice = language == "ca" && !EngineLocator.whisperModels().isEmpty ? .whisper : AppSettings.engine
        let model = AppSettings.whisperModel
        if let engine, engine.choice == choice, engine.model == model { return engine.transcriber }
        engine?.transcriber.unload()
        engine = nil
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("musita-mcp-engine.log")
        let transcriber = try choice.make(whisperModel: model, language: language, logURL: log)
        try transcriber.load()
        engine = (choice, model, transcriber)
        return transcriber
    }

    private func unloadIfIdle() {
        guard Date().timeIntervalSince(lastUse) >= Self.idleSeconds else { return }
        engine?.transcriber.unload()
        engine = nil
    }
}

extension FileTranscriptions.Job {
    fileprivate var hasFailed: Bool { if case .failed = state { return true } else { return false } }
    fileprivate var hasEnded: Bool {
        switch state {
        case .waiting, .running: return false
        case .done, .failed: return true
        }
    }
}

/// What went wrong, worded for the assistant to pass on.
enum Problem {
    static func reading(_ url: URL, _ error: Error) -> EngineError {
        let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code
        if code == Int(EPERM) {
            return EngineError("macOS doesn't let this assistant's app read \(url.path). The user can allow it in System Settings › Privacy & Security › Files and Folders (turn on the folder for the assistant's app), then ask again.")
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            return EngineError("There is no file at \(url.path). Use list_audio_files to find it.")
        }
        return EngineError("\(url.path) can't be read: \(error.localizedDescription)")
    }

    static func undecodable(_ url: URL) -> EngineError {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        if size == 0 { return EngineError("\(url.lastPathComponent) is empty: there is no audio in it.") }
        if AudioFiles.isSilentVideo(url) { return EngineError("\(url.lastPathComponent) is a video without sound: there is nothing to transcribe.") }
        return EngineError("macOS can't decode the audio of \(url.lastPathComponent). M4A, MP3, WAV, AIFF, FLAC, OGG, Opus, MP4 and MOV work; WebM and MKV have to be converted first.")
    }
}

func clock(_ seconds: Double) -> String {
    let whole = Int(seconds)
    return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
}
