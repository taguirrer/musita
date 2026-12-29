import DictationCore
import Foundation

/// The user reading a few sentences aloud so the engine learns one of their words. Each is
/// recorded, checked to be what was on screen and kept with the dictations, encrypted.
///
/// Main thread only.
final class PracticeSession: ObservableObject {
    enum Step: Equatable {
        /// Waiting for the user, with what went wrong in the last try, if anything did.
        case ready(String?)
        /// The microphone is waking up: what is said now would be lost.
        case opening
        case recording
        case checking
        case done
    }

    /// What it needs of the app.
    struct App {
        /// Why it can't listen now; nil if it can.
        var obstacle: () -> String?
        /// What the engine hears in some audio; nil if it couldn't.
        var hear: ([Float], _ language: String, @escaping (String?) -> Void) -> Void
        /// Keeps a recording, and says whether it could.
        var keep: (VoiceSample, @escaping (Bool) -> Void) -> Void
    }

    let pair: LearnedPair
    let lines: [String]
    /// The sentence being read.
    @Published private(set) var index = 0
    @Published private(set) var step = Step.ready(nil)
    @Published private(set) var level: Float = 0
    /// How many have been kept.
    @Published private(set) var kept = 0

    private let app: App
    /// The language of the sentences.
    private let language: String
    private let recorder = Recorder()
    /// Goes up with every try, so what comes late for one that is over is dropped.
    private var turn = 0
    private static let silenceLevel: Float = 0.004

    /// The language to read in: the one dictated in or, if it is detected, the interface's. Nil if
    /// it isn't one the engine is taught in.
    static func language(for engine: TeachableEngine) -> String? {
        let language = Settings.language ?? tr("es", "en")
        return engine.languages.contains(language) ? language : nil
    }

    init(_ pair: LearnedPair, language: String, app: App) {
        self.pair = pair
        self.language = language
        self.app = app
        lines = Practice.lines(for: pair, language: language)
        recorder.onLevel = { [weak self] level in
            guard let self, self.step == .recording else { return }
            self.level = level
        }
    }

    /// The microphone is on.
    var isListening: Bool { step == .opening || step == .recording }

    /// The one button: starts recording, or says that the sentence has been read.
    func press() {
        switch step {
        case .ready: record()
        case .recording: finish()
        case .opening, .checking, .done: break
        }
    }

    private func record() {
        if let obstacle = app.obstacle() { return step = .ready(obstacle) }
        turn += 1
        let turn = turn
        step = .opening
        level = 0
        recorder.start(deviceUID: Settings.inputDeviceUID, onOpen: { [weak self] failure in
            guard let self, self.turn == turn, let failure else { return }
            self.step = .ready(failure.localizedDescription)
        }, onFirstAudio: { [weak self] in
            guard let self, self.turn == turn, self.step == .opening else { return }
            self.step = .recording
        })
        // Forgotten, or longer than the model takes.
        DispatchQueue.main.asyncAfter(deadline: .now() + TrainingSet.longest + 1) { [weak self] in
            guard let self, self.turn == turn, self.isListening else { return }
            self.stop(because: self.step == .opening ? tr("No llega audio del micrófono.", "No audio from the microphone.") : Self.text(.long))
        }
    }

    private func finish() {
        let samples = recorder.stop()
        turn += 1
        level = 0
        if let problem = Practice.problem(samples, silenceLevel: Self.silenceLevel) { return step = .ready(Self.text(problem)) }
        step = .checking
        let turn = turn, line = lines[index]
        app.hear(SilenceTrimmer().trim(samples), language) { [weak self] heard in
            guard let self, self.turn == turn else { return }
            guard let heard else {
                return self.step = .ready(tr("No se ha podido comprobar. Prueba otra vez.", "Couldn't check it. Try again."))
            }
            guard Practice.matches(line, word: self.pair.meant, heard: heard) else { return self.step = .ready(Self.text(.different)) }
            self.keep(samples, line, turn)
        }
    }

    private func keep(_ samples: [Float], _ line: String, _ turn: Int) {
        // As a dictation, in the language the engine is asked for in those.
        var sample = VoiceSample(engine: "", language: Settings.language, heard: "", pasted: line, audio: samples)
        sample.id = Practice.id(kept)
        sample.practiced = true
        app.keep(sample) { [weak self] saved in
            guard let self, self.turn == turn else { return }
            guard saved else { return self.step = .ready(tr("No se ha podido guardar.", "Couldn't keep it.")) }
            self.kept += 1
            self.index += 1
            self.step = self.index == self.lines.count ? .done : .ready(nil)
        }
    }

    /// Drops what is being recorded: a dictation starts, or the user closes this.
    func stop(because why: String? = nil) {
        turn += 1
        level = 0
        if isListening { _ = recorder.stop() }
        if step != .done { step = .ready(why) }
    }

    private static func text(_ problem: Practice.Problem) -> String {
        switch problem {
        case .silent: return tr("No se ha oído nada. Acércate al micrófono y prueba otra vez.", "Nothing was heard. Move closer to the microphone and try again.")
        case .short: return tr("Ha sido muy corto. Pulsa «Listo» al terminar la frase.", "That was very short. Press “Done” once you finish the sentence.")
        case .long: return tr("Ha pasado medio minuto. Graba solo la frase.", "Half a minute went by. Record just the sentence.")
        case .different: return tr("No parece la frase de arriba. Léela otra vez.", "That doesn't sound like the sentence above. Read it again.")
        }
    }

    /// Shows it half way, for `Snapshot`.
    func pretend(_ step: Step, index: Int) {
        self.step = step
        self.index = index
        kept = index
        level = 0.05
    }
}
