import DictationCore
import Engines
import Foundation

/// Teaches the engine the user dictates with, Cohere Transcribe or Whisper large-v3-turbo, how they
/// speak while nobody uses the Mac, if they turned it on:
/// waits for the right moment, runs `NightRun` with the app's own engine out of memory, and stops
/// it at once when someone comes back. The new model is used only if it did better in the exam;
/// then the dictations it learned from are deleted. The one that was downloaded is never touched,
/// so there is always a way back to it. Each engine learns on its own, and keeps what it has
/// learned when the user changes to the other.
///
/// Main thread only.
final class NightTraining: ObservableObject {
    enum Phase: Equatable {
        case off
        /// Fetching the pieces, so far.
        case fetching(Double)
        /// They couldn't be fetched.
        case failed(String)
        /// Nil: tried not long ago, or it has just been turned on.
        case waiting(TrainingConditions.Wait?)
        case training(Double)
        case examining
    }

    @Published private(set) var phase = Phase.off
    /// The one being taught: the last loaded that can be.
    @Published private(set) var engine: TeachableEngine
    @Published private var logs: [TeachableEngine: TrainingLog]
    private(set) var log: TrainingLog {
        get { logs[engine] ?? TrainingLog() }
        set { logs[engine] = newValue }
    }

    /// What it needs of the app.
    struct App {
        /// Dictating, in a meeting or in a chat.
        var isBusy: () -> Bool
        /// What the user dictates with, if it is loaded and can be taught.
        var engine: () -> TeachableEngine?
        /// Lets go of every engine, then calls back.
        var letGo: (@escaping () -> Void) -> Void
        /// Loads them again.
        var comeBack: () -> Void
        /// Deletes these recordings.
        var forget: ([UUID]) -> Void
        var notes: () -> [LearnedPair]
        /// The terms of the user's dictionary.
        var vocabulary: () -> [String]
        /// How the engine's model in use did with each of the user's names; nil once it is the original.
        var examined: (TeachableEngine, [(name: String, tally: Exam.Tally)]?) -> Void
    }

    private let app: App
    private let voice: VoiceStore
    private var pieces: TrainingPieces
    /// Fetching and deleting them, one after the other: they share a folder, and the user may turn
    /// this off and on again.
    private let piecesQueue = DispatchQueue(label: "musita.training.pieces", qos: .utility)
    private var timer: Timer?
    private var run: NightRun?
    /// Keeps the Mac from falling asleep.
    private var awake: NSObjectProtocol?

    private static let pace: (waiting: TimeInterval, running: TimeInterval) = (30, 1)

    private var folder: URL { EngineLocator.trainingFolder(of: engine) }
    private var work: URL { Self.work(engine) }
    private static func work(_ engine: TeachableEngine) -> URL { EngineLocator.trainingFolder(of: engine).appendingPathComponent("New") }
    private static func state(_ engine: TeachableEngine) -> URL { EngineLocator.trainingFolder(of: engine).appendingPathComponent("State.json") }

    /// - Parameter engine: the one the user has chosen, if it can be taught.
    init(voice: VoiceStore, engine: TeachableEngine?, app: App) {
        self.voice = voice
        self.app = app
        self.engine = engine ?? .cohere
        pieces = TrainingPieces(folder: EngineLocator.trainingFolder.appendingPathComponent("Pieces"))
        logs = Dictionary(uniqueKeysWithValues: TeachableEngine.allCases.map { ($0, TrainingLog(contentsOf: Self.state($0))) })
    }

    /// Training is only offered where it fits: an Apple chip and 16 GB.
    static let isPossible: Bool = {
        #if arch(arm64)
        return TrainingPieces.scripts != nil && ProcessInfo.processInfo.physicalMemory >= 16_000_000_000
        #else
        return false
        #endif
    }()

    var isRunning: Bool { run != nil }

    /// The engine has a model of the user's own, which is the one in use with that engine chosen.
    var hasLearned: Bool { EngineLocator.original(of: engine).flatMap(EngineLocator.tunedModel) != nil }

    /// Another engine is loaded: from now on this is about it.
    func follow(_ loaded: TeachableEngine?) {
        // What is being trained or examined is still the other's.
        guard run == nil, let loaded, loaded != engine else { return }
        engine = loaded
    }

    // MARK: On and off

    /// Goes on as the settings say: at launch, and when the user turns it on.
    func start() {
        guard Settings.trainAtNight, Self.isPossible else { return }
        guard pieces.isReady else { return fetch() }
        phase = .waiting(nil)
        pace(Self.pace.waiting)
        tick()
    }

    private func fetch() {
        if case .fetching = phase { return }
        phase = .fetching(0)
        let pieces = TrainingPieces(folder: pieces.folder)
        self.pieces = pieces
        makeFolder()
        Log.write("training: fetching the pieces")
        piecesQueue.async { [weak self] in
            let result = Result {
                try pieces.fetch { done in
                    DispatchQueue.main.async { if self?.pieces === pieces, case .fetching = self?.phase { self?.phase = .fetching(done) } }
                }
            }
            if case .failure = result { pieces.delete() }
            DispatchQueue.main.async {
                // Turned off meanwhile, or off and on again: whoever did that deletes them.
                guard let self, self.pieces === pieces, Settings.trainAtNight else { return }
                switch result {
                case .success:
                    Log.write("training: the pieces are here")
                    self.start()
                case let .failure(error):
                    Log.write("training: the pieces didn't come: \(error.localizedDescription)")
                    self.phase = .failed(error is Helper.Failure || error is FileDownload.Failure
                        ? tr("No se pudo descargar lo necesario", "Couldn't download what it needs") : error.localizedDescription)
                }
            }
        }
    }

    /// After a failed download.
    func tryAgain() { if case .failed = phase { start() } }

    /// The user turned it off: what it needs goes. What was learned stays in use.
    func stop() {
        halt()
        pieces.cancel()
        dropAllNew()
        pieces.forget()
        piecesQueue.async { [pieces] in pieces.delete() }
        pieces = TrainingPieces(folder: pieces.folder)
        phase = .off
    }

    /// The recordings are gone, and with them what was being made of them.
    func voiceDeleted() {
        run?.stop()
        dropAllNew()
    }

    /// Back to the model that was downloaded. Voice from now on can teach it again.
    func goBack() {
        run?.stop()
        dropNew()
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("Mine"))
        log.forget()
        save()
        app.examined(engine, nil)
        Log.write("training: \(engine.rawValue) is back to the original model")
        if run == nil { app.comeBack() }
    }

    /// The app is closing.
    func quit() {
        halt()
        pieces.cancel()
    }

    private func halt() {
        timer?.invalidate()
        timer = nil
        run?.stop()
        stayAwake(false)
    }

    // MARK: Waiting

    private func pace(_ seconds: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = seconds / 5
    }

    private func tick() {
        if let run {
            if let why = MacState.conditions(busy: app.isBusy(), givesBack: 0).toGoOn {
                Log.write("training: stopped (\(why))")
                run.stop()
            }
            return
        }
        guard let loaded = app.engine(), !EngineLocator.leavesTunedAside.contains(loaded), pieces.isReady,
              let original = EngineLocator.original(of: loaded) else { return wait(nil) }
        follow(loaded)
        if let date = log.notBefore, date > Date() { return wait(nil) }
        // Another original: what was half done was for the one before.
        if log.original != original.lastPathComponent, log.pending != nil || log.original != nil { startOver() }
        let minutes = log.newMinutes(voice.files())
        if log.pending == nil, minutes < TrainingLog.minutesNeeded {
            return wait(.voice(Int(minutes), of: Int(TrainingLog.minutesNeeded)))
        }
        let now = MacState.conditions(busy: app.isBusy(), givesBack: engine.memory)
        if let why = now.toStart { return wait(why, awake: now.worthStayingAwake) }
        begin(original)
    }

    private func wait(_ why: TrainingConditions.Wait?, awake: Bool = false) {
        if phase != .waiting(why) { phase = .waiting(why) }
        stayAwake(awake)
    }

    private func stayAwake(_ on: Bool) {
        guard on != (awake != nil) else { return }
        if on {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Learning the user's voice")
        } else if let awake {
            ProcessInfo.processInfo.endActivity(awake)
            self.awake = nil
        }
    }

    // MARK: The night

    private func begin(_ original: URL) {
        let current = EngineLocator.tunedModel(of: original)
        let adapter = NightRun.adapter(in: folder.appendingPathComponent("Mine"))
        let places = NightRun.Places(engine: engine, pieces: pieces, voice: voice, work: work, original: original, current: current,
                                     adapter: current != nil && FileManager.default.fileExists(atPath: adapter.path) ? adapter : nil)
        let run = NightRun(places, language: Settings.language, vocabulary: app.vocabulary())
        self.run = run
        let pending = FileManager.default.fileExists(atPath: NightRun.model(in: work, of: original).path) ? log.pending : nil
        let notes = app.notes()
        phase = pending == nil ? .training(0) : .examining
        stayAwake(true)
        pace(Self.pace.running)
        app.letGo {
            Thread.detachNewThread { [weak self] in
                let result = Result {
                    try run.run(notes: notes, pending: pending, onStep: { step in
                        DispatchQueue.main.async {
                            guard let self, self.run === run else { return }
                            switch step {
                            case let .training(done): self.phase = .training(done)
                            case .examining: self.phase = .examining
                            }
                        }
                    }, onTrained: { made in
                        DispatchQueue.main.async {
                            guard let self, self.run === run else { return }
                            self.log.pending = made
                            self.log.original = original.lastPathComponent
                            self.save()
                        }
                    })
                }
                DispatchQueue.main.async { self?.end(run, result, original) }
            }
        }
    }

    private func end(_ ended: NightRun, _ result: Result<NightRun.Outcome, Error>, _ original: URL) {
        guard run === ended else { return }
        run = nil
        switch result {
        case let .success(outcome): settle(outcome, original)
        case .failure(is CancellationError): break
        case let .failure(error):
            // Not over and over the same night.
            Log.write("training: \(error is Helper.Failure || error is NightRun.Failure ? error.localizedDescription : String(describing: type(of: error)))")
            dropNew()
            log.notBefore = Date().addingTimeInterval(20 * 3600)
            save()
        }
        app.comeBack()
        guard timer != nil else { return }
        stayAwake(false)
        phase = .waiting(nil)
        pace(Self.pace.waiting)
    }

    private func settle(_ outcome: NightRun.Outcome, _ original: URL) {
        // Without it, the recordings were deleted, or the user went back to the original.
        guard let made = log.pending else { return }
        var accepted = outcome.verdict == .better
        Self.write(outcome)
        if accepted {
            do { try adopt(original) } catch {
                Log.write("training: couldn't put the new model in place: \(error.localizedDescription)")
                accepted = false
            }
        }
        dropNew()
        let isOwn = accepted || hasLearned
        log.original = isOwn ? original.lastPathComponent : nil
        // The original getting a name right isn't something learned.
        if isOwn { app.examined(engine, Array(zip(outcome.names, (accepted ? outcome.trained : outcome.current).names)).map { (name: $0, tally: $1) }) }
        log.upTo = made.upTo
        log.add(TrainingLog.Night(date: Date(), dictations: made.studied.count, minutes: made.minutes,
                                  before: outcome.current.own, after: outcome.trained.own, accepted: accepted))
        save()
        if accepted { app.forget(made.studied) }
    }

    /// Only counts, as everything in the log.
    static func write(_ outcome: NightRun.Outcome) {
        func line(_ name: String, _ marks: Exam.Marks) -> String {
            let general = marks.general.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f %%", $0.key, $0.value.rate * 100) }
            return "\(name) \(marks.own.errors) of \(marks.own.words) words wrong, names \(marks.own.found) of \(marks.own.said)"
                + " (\(marks.own.invented) made up), general \(general.joined(separator: ", "))"
        }
        Log.write("training: \(line("original", outcome.original)); \(line("in use", outcome.current)); \(line("new", outcome.trained)): \(outcome.verdict)")
    }

    /// Puts the new model where the engine looks for it.
    private func adopt(_ original: URL) throws {
        let fm = FileManager.default
        guard let place = EngineLocator.tunedPlace(of: original) else { throw POSIXError(.EINVAL) }
        let mine = place.deletingLastPathComponent()
        try fm.createDirectory(at: mine, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (new, old) in [(NightRun.adapter(in: work), NightRun.adapter(in: mine)), (NightRun.model(in: work, of: original), place)] {
            guard rename(new.path, old.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    // MARK: Files

    /// Nothing of the training goes into Time Machine: it is large, and made from the voice.
    private func makeFolder() {
        var folder = EngineLocator.trainingFolder
        for place in [folder, self.folder] {
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    private func dropNew() { dropNew(of: engine) }

    private func dropAllNew() { TeachableEngine.allCases.forEach(dropNew) }

    private func dropNew(of engine: TeachableEngine) {
        try? FileManager.default.removeItem(at: Self.work(engine))
        guard logs[engine]?.pending != nil else { return }
        logs[engine]?.pending = nil
        save(engine)
    }

    /// The downloaded model is another version's: the user's own was made from the one before.
    private func startOver() {
        dropNew()
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("Mine"))
        log.forget()
        save()
        app.examined(engine, nil)
    }

    private func save() { save(engine) }

    private func save(_ engine: TeachableEngine) {
        makeFolder()
        do { try logs[engine]?.save(to: Self.state(engine)) } catch { Log.write("training: couldn't save its state: \(error.localizedDescription)") }
    }

    /// Shows it as it would be, for `Snapshot`.
    func pretend(_ phase: Phase, _ log: TrainingLog) {
        self.phase = phase
        self.log = log
    }
}
