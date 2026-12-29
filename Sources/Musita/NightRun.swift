import CryptoKit
import DictationCore
import Engines
import Foundation

/// One go at teaching the engine the user's voice: picks the dictations, trains on them and has
/// the result examined against the model in use. It changes nothing outside its own folder:
/// `NightTraining` decides what to do with what comes out.
///
/// The audio is decrypted here, in memory, and handed to the programs through a pipe.
final class NightRun {
    struct Places {
        var engine: TeachableEngine
        var pieces: TrainingPieces
        /// The kept dictations.
        var voice: VoiceStore
        /// Where the new model is made.
        var work: URL
        /// The model that was downloaded.
        var original: URL
        /// The user's own in use and what it was made with, if there is one.
        var current: URL?
        var adapter: URL?
    }

    enum Step: Equatable { case training(Double), examining }

    enum Failure: LocalizedError {
        case tooLittle, noKey

        var errorDescription: String? {
            switch self {
            case .tooLittle: return "too little to learn from"
            case .noKey: return "no key for the recordings"
            }
        }
    }

    struct Outcome {
        var verdict: Exam.Verdict
        var trained: Exam.Marks
        var current: Exam.Marks
        var original: Exam.Marks
        /// The names asked about, in the order of `Exam.Marks.names`.
        var names: [String]
    }

    /// It takes at least this much to learn anything from: the rest may be too long, in doubt or
    /// kept for the exam.
    static let leastSeconds = 600.0
    private let least: Double
    /// Dictations younger than this may still get fixes.
    private static let settled: TimeInterval = 1800

    private let places: Places
    /// The language chosen in Settings.
    private let language: String?
    /// Terms of the dictionary, which Whisper is told to expect.
    private let vocabulary: [String]
    private let lock = NSLock()
    private var stopped = false
    private var helper: Helper?

    init(_ places: Places, language: String?, vocabulary: [String], least: Double = NightRun.leastSeconds) {
        self.least = least
        self.places = places
        self.language = language
        self.vocabulary = vocabulary
    }

    /// The new model, a file of the same kind as the one it is made from.
    static func model(in work: URL, of original: URL) -> URL { work.appendingPathComponent("tuned").appendingPathExtension(original.pathExtension) }
    static func adapter(in work: URL) -> URL { work.appendingPathComponent("adapter.safetensors") }

    /// Does it all, blocking this thread, which can't be the main one.
    /// - Parameters:
    ///   - pending: a model trained before that only needs its exam.
    ///   - onTrained: the new model is there, and what it was made from.
    func run(notes: [LearnedPair], pending: TrainingLog.Pending?, onStep: @escaping (Step) -> Void,
             onTrained: @escaping (TrainingLog.Pending) -> Void) throws -> Outcome {
        guard let key = VoiceKey.get() else { throw Failure.noKey }
        let files = places.voice.files().filter { Date().timeIntervalSince($0.date) > Self.settled }
        var candidates: [TrainingSet.Candidate] = []
        for file in files {
            try goOn()
            if let sample = try? places.voice.load(file.url, key: key) { candidates.append(TrainingSet.Candidate(sample)) }
        }
        // The spelling checker only works on the main thread.
        let set = TrainingSet(candidates, languages: places.engine.languages, notes: notes, everyday: { words in DispatchQueue.main.sync { words.filter(Speller.isOrdinary) } },
                              misspelt: { words in DispatchQueue.main.sync { words.filter(Speller.isTypo) } })
        let urls = Dictionary(uniqueKeysWithValues: files.map { ($0.url.deletingPathExtension().lastPathComponent, $0.url) })
        func block(_ item: TrainingSet.Item) throws -> Data {
            guard let url = urls[item.id.uuidString] else { throw Failure.tooLittle }
            return try SampleBlocks.dictation(item.text, language: item.language, audio: places.voice.load(url, key: key).audio)
        }

        Log.write(String(format: "training: %d recordings, %d of %.0f min to learn from and %d for the exam", files.count,
                         set.study.count, set.studySeconds / 60, set.exam.count))
        if pending == nil {
            guard set.studySeconds >= least, !set.exam.isEmpty else { throw Failure.tooLittle }
            try train(set.study, block, onStep)
            onTrained(TrainingLog.Pending(studied: set.study.map(\.id), minutes: set.studySeconds / 60,
                                          upTo: files.last?.date ?? Date()))
        }
        guard !set.exam.isEmpty else { throw Failure.tooLittle }
        onStep(.examining)
        return try examine(set, block)
    }

    /// Ends it on the spot. `run` throws `CancellationError`.
    func stop() {
        lock.withLock {
            stopped = true
            helper?.stop()
        }
    }

    private func goOn() throws { if lock.withLock({ stopped }) { throw CancellationError() } }

    private func start(_ program: URL, _ arguments: [String], environment: [String: String] = Helper.environment()) throws -> Helper {
        let helper = Helper(program, arguments, environment: environment, folder: places.work)
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            self.helper = helper
        }
        return helper
    }

    // MARK: Training

    /// What `train.py` reads first.
    private struct Job: Encodable {
        var engine: TeachableEngine
        var languages: [String]
        var model, speech, original, tuned, learned: String
        var adapter: String?
        var automatic: Bool
    }

    /// The lines `train.py` prints that matter here.
    private struct Line: Decodable {
        var progress: Double?
        var epoch: Double?
        var of: Double?
        var loss: Double?
        var error: String?
        var at: String?
        var done: Bool?
    }

    private func train(_ items: [TrainingSet.Item], _ block: @escaping (TrainingSet.Item) throws -> Data, _ onStep: @escaping (Step) -> Void) throws {
        guard let scripts = TrainingPieces.scripts else { throw Helper.Failure(what: "no training programs") }
        let fm = FileManager.default
        try? fm.removeItem(at: places.work)
        try fm.createDirectory(at: places.work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        onStep(.training(0))
        let job = Job(engine: places.engine, languages: places.engine.languages, model: places.pieces.model(of: places.engine).path,
                      speech: places.pieces.speech.path, original: places.original.path,
                      tuned: Self.model(in: places.work, of: places.original).path, learned: Self.adapter(in: places.work).path,
                      adapter: places.adapter?.path, automatic: language == nil)
        Log.write(String(format: "training: %@, %d dictations, %.0f min%@", places.engine.rawValue, items.count, items.reduce(0) { $0 + $1.seconds } / 60,
                         places.adapter == nil ? "" : ", going on from the last one"))
        let started = Date()
        var finished = false
        let helper = try start(places.pieces.python, ["-B", scripts.appendingPathComponent("train.py").path],
                               environment: Helper.environment(["HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"]))
        try helper.run(feed: { write in
            try write(SampleBlocks.block(job))
            for item in items { try write(block(item)) }
        }, onLine: { text in
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)) else { return }
            if let progress = line.progress { onStep(.training(progress)) }
            if let epoch = line.epoch, let of = line.of {
                Log.write(String(format: "training: round %.0f of %.0f, loss %.3f", epoch, of, line.loss ?? 0))
            }
            if let error = line.error { Log.write("training: \(error) at \(line.at ?? "?")") }
            finished = finished || line.done == true
        })
        guard finished else { throw Helper.Failure(what: "the training ended early") }
        Log.write(String(format: "training: done in %.0f min", Date().timeIntervalSince(started) / 60))
    }

    // MARK: Exam

    private func examine(_ set: TrainingSet, _ block: @escaping (TrainingSet.Item) throws -> Data) throws -> Outcome {
        guard let app = Bundle.main.executableURL else { throw Helper.Failure(what: "no examiner") }
        let models = [places.original, places.current, Self.model(in: places.work, of: places.original)].compactMap { $0 }
        let request = Examiner.Request(engine: places.engine, models: models.map(\.path), voiceModel: EngineLocator.vadModel()?.path,
                                       speech: places.pieces.speech.path, languages: places.engine.languages, names: set.names,
                                       vocabulary: vocabulary, automatic: language == nil, log: places.work.appendingPathComponent("engine.log").path)
        var marks: [Exam.Marks] = []
        let helper = try start(app, ["--examine"])
        try helper.run(feed: { write in
            try write(SampleBlocks.block(request))
            for item in set.exam { try write(block(item)) }
        }, onLine: { text in
            if let mark = try? JSONDecoder().decode(Exam.Marks.self, from: Data(text.utf8)) { marks.append(mark) }
        })
        guard marks.count == models.count, let original = marks.first, let trained = marks.last else {
            throw Helper.Failure(what: "the exam ended early")
        }
        let current = places.current == nil ? original : marks[1]
        return Outcome(verdict: Exam.verdict(trained: trained, current: current, original: original),
                       trained: trained, current: current, original: original, names: set.names)
    }
}
