import AppKit
import AVFoundation
import Combine
import DictationCore

/// Reads the panel's text aloud with the voices macOS has, on this Mac and with nothing to
/// download. Which one is up to `SpeechVoice`: a better one the user adds in System Settings is
/// used by itself. Someone who has a voice made from their own can have it read instead, with
/// macOS's to fall back on: see `OwnVoiceReader`.
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum State: Equatable {
        case idle
        /// Asked macOS to read; no sound yet.
        case preparing
        case speaking
        case failed(String)
    }

    @Published private(set) var state = State.idle {
        didSet { if state == .idle { reading = nil } }
    }
    /// The text being read; nil when nothing is. A list row with this text shows its button as
    /// a stop.
    @Published private(set) var reading: String?
    /// Reading, but held where it was: `resume()` goes on from there.
    @Published private(set) var isPaused = false
    private var lastText: String?

    /// One for each text, so that what an old one still has to say about itself is ignored.
    private var synthesizer: AVSpeechSynthesizer?
    /// The same, when it is the user's own voice that reads.
    private var ownVoice: OwnVoiceReader?

    /// A speaker frozen in one state, for screenshots.
    init(preview: State = .idle) {
        super.init()
        state = preview
    }

    var isBusy: Bool { state == .preparing || state == .speaking }

    /// The speaker button: reads `text`, or stops what is being read. Pressed while another
    /// text is being read, it reads this one instead.
    func toggle(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let same = isBusy && text == reading
        stop()
        if !same, !text.isEmpty { speak(text) }
    }

    /// After a failure, the last text again.
    func retry() {
        if let lastText { toggle(lastText) }
    }

    /// Whether `text` is the one being read.
    func isReading(_ text: String) -> Bool {
        isBusy && reading == text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Holds the reading where it is.
    func pause() {
        guard state == .speaking, !isPaused else { return }
        if let ownVoice { ownVoice.pause() } else if synthesizer?.pauseSpeaking(at: .immediate) != true { return }
        isPaused = true
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        ownVoice?.resume()
        synthesizer?.continueSpeaking()
    }

    func togglePause() { isPaused ? resume() : pause() }

    /// Stops reading; what is left is dropped.
    func stop() {
        guard isBusy else { return }
        let old = synthesizer
        ownVoice?.stop()
        finish(.idle)
        old?.stopSpeaking(at: .immediate)
    }

    /// Clears an error so the popup goes away.
    func dismiss() {
        if case .failed = state { state = .idle }
    }

    private func speak(_ text: String) {
        lastText = text
        let language = SpeechVoice.language(of: text)
        if Settings.ownVoice, OwnVoiceReader.isInstalled, (language ?? UILanguage.current.rawValue) == "es" {
            speakInOwnVoice(text)
        } else {
            speak(text, of: text, language: language)
        }
    }

    private func speakInOwnVoice(_ text: String) {
        Log.write("voice: reading \(text.count) characters with the user's own")
        reading = text
        state = .preparing
        var reader: OwnVoiceReader?
        reader = OwnVoiceReader(text) { [weak self] event in
            guard let self, let current = self.ownVoice, current === reader else { return }
            switch event {
            case .speaking: self.state = .speaking
            case .finished: self.finish(.idle)
            case let .failed(rest):
                self.ownVoice = nil
                self.isPaused = false
                self.speak(rest, of: text, language: "es")
            }
        }
        ownVoice = reader
    }

    /// With a voice of macOS's. `text` is what is left to read of `whole`.
    private func speak(_ text: String, of whole: String, language: String?) {
        guard let voice = Self.voice(for: language) else {
            return finish(.failed(tr("macOS no tiene ninguna voz instalada. Añade una en Ajustes del Sistema › Accesibilidad › Lectura y voz.",
                                     "macOS has no voice installed. Add one in System Settings › Accessibility › Read & Speak.")))
        }
        Log.write("voice: reading \(text.count) characters with \(voice.id)")
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voice.id)
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        self.synthesizer = synthesizer
        reading = whole
        state = .preparing
        synthesizer.speak(utterance)
        // The button only spins until there is sound: don't leave it like that.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.synthesizer === synthesizer, self.state == .preparing else { return }
            Log.write("voice: no sound after 10 s")
            self.finish(.failed(tr("La voz de macOS no responde; vuelve a probar", "The macOS voice isn't answering; try again")))
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func finish(_ state: State) {
        synthesizer = nil
        ownVoice = nil
        isPaused = false
        self.state = state
    }

    // MARK: What macOS says

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            if self.synthesizer === synthesizer { self.state = .speaking }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { ended(synthesizer) }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { ended(synthesizer) }

    private func ended(_ synthesizer: AVSpeechSynthesizer) {
        DispatchQueue.main.async {
            if self.synthesizer === synthesizer { self.finish(.idle) }
        }
    }

    // MARK: Voices

    /// The voice that reads `language`, or the app's language when it is nil or has none.
    static func voice(for language: String?) -> SpeechVoice? {
        // macOS has some 180, and asking for each language's default is what takes long.
        let wanted = [language, UILanguage.current.rawValue].compactMap { $0?.prefix { $0 != "-" } }
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { voice in wanted.contains { voice.language.hasPrefix($0) } }
        let defaults = Set(Set(voices.map(\.language)).compactMap { AVSpeechSynthesisVoice(language: $0)?.identifier })
        return SpeechVoice.choose(from: voices.map {
            SpeechVoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue, isDefault: defaults.contains($0.identifier))
        }, language: language, fallback: UILanguage.current.rawValue, preferred: Locale.preferredLanguages)
    }

    /// Where macOS lets the user download more natural voices.
    static func openVoiceSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
    }
}

extension Speaker {
    /// `Musita --say "text"`: reads `text` aloud, printing each state; exits when it is done.
    static func say(_ text: String) -> Never {
        let speaker = Speaker()
        var started = false
        let watch = speaker.$state.sink { state in
            switch state {
            case .idle:
                if started { exit(0) }
            case .preparing:
                started = true
                print("preparing")
            case .speaking: print("speaking")
            case let .failed(why):
                print("failed: \(why)")
                exit(1)
            }
            fflush(stdout)
        }
        speaker.toggle(text)
        guard speaker.isBusy else { exit(0) }  // nothing to read
        withExtendedLifetime(watch) { RunLoop.main.run() }
        exit(0)
    }
}
