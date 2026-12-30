import AppKit
import AVFoundation
import DictationCore
import Engines
import Foundation

/// Runs a dictation from key press to pasted text: record while the key says so, transcribe on
/// this Mac, clean up, apply the dictionary and snippets, offer it restyled if a style is
/// chosen, paste.
final class DictationController {
    enum Status: Equatable {
        case loading
        /// The chosen engine has no model here and the user hasn't asked for one to be fetched.
        case noModel
        /// Fetching the models the chosen engine needs; `downloads` says how far it has got.
        case downloading
        case ready(engine: String)
        case failed(String)
    }

    private(set) var status = Status.loading { didSet { onChange() } }
    private(set) var isRecording = false {
        didSet {
            hotkeys.isDictating = isRecording && !isInMeeting
            onChange()
        }
    }
    /// Turns the volume down while recording, when Settings say so.
    private let ducker = VolumeDucker()
    /// Called on the main queue when `status`, `isRecording` or the history changes.
    var onChange: () -> Void = {}
    /// The user clicked the warning that the microphone gives no audio: show them the inputs.
    var onCheckInput: () -> Void = {}
    /// The words of the recording under way, as they come: what the main engine has settled,
    /// then the live preview's guess at the rest. Empty between recordings.
    private(set) var liveText = ""
    /// Called on the main queue whenever `liveText` changes, several times a second.
    var onLiveText: (String) -> Void = { _ in }
    /// Off from the menu bar panel: no key, no clipboard, no models in memory.
    private(set) var isEnabled = Settings.enabled
    /// When the meeting under way started; nil when there is none.
    private(set) var meetingStartedAt: Date?
    var isInMeeting: Bool { meetingStartedAt != nil }
    /// What is copied, kept for the history and for ⌘ + arrows.
    let clipboard: ClipboardWatcher
    /// Model files being fetched: the engine's, or a feature's the user just turned on.
    let downloads = ModelDownloads()
    /// The engine loading now came from a download: say so once it is ready.
    private var announceReady = false
    /// What the engine last waited for, to stop it if the choice changes to one that doesn't.
    private var engineFetch: [DownloadableModel] = []

    let history: HistoryStore
    /// The pronunciations noted from the user's edits, to train the engines on.
    let learned: LearnedStore
    /// How long recent dictations made the user wait, to suggest lighter or richer settings.
    let performance: PerformanceLog
    var hotkeyActive: Bool { hotkeys.isActive }
    /// Recording, or turning a recording into text: the app must not close now.
    var isBusy: Bool { isRecording || isStarting || isTranscribing || isResolving || choice != nil || chat.isOn || practice?.isListening == true }
    /// The sentences being read aloud to practise a word, if any.
    private(set) var practice: PracticeSession?
    /// When the last dictation started or its text arrived.
    private(set) var lastDictation: Date?

    /// Below this, a recording is a slip of the finger.
    private static let shortestSeconds = 0.3
    /// Peak RMS under which a recording is silence (about -48 dBFS).
    private static let silenceLevel: Float = 0.004
    /// A forgotten hands-free dictation stops by itself.
    private static let longestSeconds = 600.0
    /// After this long with nothing at all from the microphone, the pill says so.
    private static let deadInputSeconds = 1.5
    /// A meeting is longer: a whole class, with room to spare.
    private static let longestMeetingSeconds = 4 * 3600.0

    private var machine = HotkeyStateMachine()
    private let recorder = Recorder()
    /// The other side of a call, during a meeting.
    private let callRecorder = CallRecorder()
    /// Notices calls, to offer a meeting and to end it with them.
    private let callWatcher = CallWatcher()
    /// What the meeting under way has to do with a call: it is about it if there was one when it
    /// started, and then it ends with it. If the call came later there may be more to the
    /// meeting, so its end is asked.
    private var meetingFollowsCall = false
    /// Where the meeting's recording is cut when it ends with its call.
    private var callCut = CallCut()
    /// Goes up when a call's end, or its beginning, no longer matters: see `offerMeeting`.
    private var callNotice = 0
    /// Where calls are asked about.
    private let banner = CallBanner()
    /// The app of the call the user doesn't want transcribed, until it ends: letting go of the
    /// microphone and taking it again doesn't make it another call.
    private var declinedCall: String?
    private let hotkeys = HotkeyMonitor()
    private let hud = HUD()
    private let watcher = FieldWatcher()
    /// What was learned while the pill was busy with a dictation, to be said once it is free.
    private var waitingOffer: (() -> Void)?
    private var isStarting = false
    private var isTranscribing = false
    /// Settling the words in doubt of a dictation about to be pasted.
    private var isResolving = false
    private var engine: Transcriber?
    /// Everything that touches the engine runs here, one thing at a time.
    private let engineSlot = EngineSlot(label: "musita.engine")
    /// A spoken conversation with Claude. While it is on there are no dictations nor meetings.
    private lazy var chat = makeChat()
    var isChatting: Bool { chat.isOn }
    /// The dictation key went down in a chat and no other key has been pressed since.
    private var chatKeyIsAlone = false
    /// Tells a voice from other sounds before the engine hears them. Used on `engineSlot`; nil
    /// until its model is on disk.
    private var voiceDetector: VoiceDetector?
    private var loadGeneration = 0
    private var recordingID = 0
    /// The pieces of the recording under way that have been sent to the engine.
    private var live: LiveTranscript?
    /// Looks every second for a piece of the recording ready to send.
    private var chunkTimer: Timer?
    private let chunker = Chunker()
    /// Where dictations are kept for training, when the user asked for it.
    private let voice = VoiceStore(folder: Settings.voiceFolder)
    /// Teaches the engine the user's voice while the Mac is idle, if they turned it on.
    private(set) lazy var training = makeTraining()
    /// Saving and pruning, off the main queue, one at a time.
    private let voiceQueue = DispatchQueue(label: "musita.voice", qos: .utility)
    private var warnedVoiceNotKept = false
    /// The loudest the microphone has been in the recording under way.
    private var loudest: Float = 0
    /// The pill is saying the microphone gives no audio.
    private var warnedDeadInput = false
    /// The recording under way had the volume turned down: it is to go back up.
    private var loweredVolume = false
    /// A dictation the pill shows restyled, waiting for the user to pick a version.
    private var choice: PendingChoice?
    private var choiceID = 0

    private struct PendingChoice {
        let id: Int
        let original: String
        let rewrite: String
        let deliver: Delivery
    }

    /// Pastes the text given (and keeps it in the history), or with `paste` false only keeps it.
    private typealias Delivery = (_ text: String, _ isRewrite: Bool, _ paste: Bool) -> Void

    /// How dictations are written in the app in front.
    private static var writingHere: Writing { Settings.writing(in: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) }

    /// Unanswered for this long, the offer goes away and nothing is pasted: by then the user is
    /// likely somewhere else. The dictation stays in the history and ⌃⌘V pastes it.
    private static let choicePatience: TimeInterval = 30

    /// The light model that guesses the words as they are said (`Settings.livePreview`).
    private var previewEngine: Transcriber?
    private var previewModel: URL?
    private let previewSlot = EngineSlot(label: "musita.preview")
    private var previewBusy = false
    /// The second engine, asked only about words that may be a misheard name.
    private let nameListener = NameListener()
    private let speakerListener = SpeakerListener()
    /// What takes out repeated words needs data of each language that macOS may not have yet.
    private let wordTaggers = WordTaggers(log: Log.write)
    /// The text isn't kept waiting for it longer than this: the first time, its model may still
    /// be on its way from the disk.
    private static let namesPatience = 4.0
    private var previewTimer: Timer?
    private var preview = PreviewText()
    /// A meeting's transcript, when it ends.
    var onMeetingText: (String) -> Void = { _ in }
    /// Which clipboard ⌘ + arrows is showing (0 = the newest), while the key is held.
    private var browseIndex: Int?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(history: HistoryStore, learned: LearnedStore = LearnedStore(url: nil),
         performance: PerformanceLog = PerformanceLog(url: nil),
         clipboard: ClipboardStore = ClipboardStore(url: nil, folder: nil)) {
        self.history = history
        self.learned = learned
        self.performance = performance
        self.clipboard = ClipboardWatcher(store: clipboard)
    }

    func start() {
        ducker.recover()
        recorder.onLevel = { [weak self] level in
            guard let self, self.isRecording else { return }
            self.loudest = max(self.loudest, level)
            self.hud.level(level)
            if self.warnedDeadInput, level >= AudioInputs.deadLevel {
                self.warnedDeadInput = false
                Log.write("recording: the microphone came back")
                self.hud.endAlert()
            }
        }
        callRecorder.onSilence = { [weak self] in
            self?.warnAboutCall(tr("No llega el audio de la llamada", "No audio from the call"))
        }
        callRecorder.onFailure = { [weak self] in
            self?.warnAboutCall(tr("No se puede grabar la llamada, solo tu voz", "Can't record the call, only your voice"))
        }
        callWatcher.onEvent = { [weak self] in self?.callChanged($0) }
        callWatcher.onSilence = { [weak self] in self?.callFellSilent(since: $0) }
        callWatcher.isOn = isEnabled && Settings.offerCalls
        hud.onClick = { [weak self] in
            guard let self else { return }
            if self.chat.isOn { self.chat.clicked() } else { self.toggleHandsFree() }
        }
        hud.onCancel = { [weak self] in
            if self?.chat.isOn == true { return self?.chat.end() ?? () }
            guard let self, self.machine.isRecording else { return }
            self.perform(self.machine.otherKey(isEscape: true))
        }
        hud.hint = Self.hint(for: Settings.hotkey)
        hud.showIdle()

        hotkeys.hotkey = Settings.hotkey
        // Timed by when the key moved, not by when this code got to run: a busy main thread
        // would turn a tap into a hold otherwise.
        hotkeys.onDown = { [weak self] time in
            // The key doesn't end a meeting: the panel's button does.
            guard let self, self.isEnabled, !self.isInMeeting else { return }
            if self.chat.isOn { return self.chatKeyIsAlone = true }
            self.perform(self.machine.keyDown(at: time))
        }
        hotkeys.onUp = { [weak self] time in
            guard let self else { return }
            if let index = self.browseIndex {
                self.browseIndex = nil
                return self.pasteClip(at: index)
            }
            guard !self.isInMeeting else { return }
            if self.chat.isOn {
                // In a chat the key only counts on its own: with another it is ⌘C or the like.
                if self.chatKeyIsAlone { self.chat.pressed() }
                return self.chatKeyIsAlone = false
            }
            self.perform(self.machine.keyUp(at: time))
        }
        hotkeys.onArrow = { [weak self] step in self?.browse(step) }
        hotkeys.onOtherKey = { [weak self] isEscape in
            guard let self else { return }
            self.chatKeyIsAlone = false
            if self.browseIndex != nil, isEscape {
                self.browseIndex = nil
                return self.hud.showIdle()
            }
            guard self.machine.isRecording, !self.isInMeeting else { return }
            let action = self.machine.otherKey(isEscape: isEscape)
            // Which key is never written down: only that one ended the dictation.
            if action == .cancel { Log.write("hotkey: another key cancelled the dictation") }
            self.perform(action)
        }
        hotkeys.onPasteLast = { [weak self] in self?.pasteLast() }
        hotkeys.onReturn = { [weak self] in
            self?.watcher.returnPressed()
            self?.chat.returnPressed()
        }
        hotkeys.onChoice = { [weak self] choice in
            guard let self else { return }
            if self.chat.isOn { self.chat.answered(choice) } else { self.pick(choice) }
        }
        watcher.onFinished = { [weak self] findings in self?.learn(findings) }
        watcher.onReviewed = { [weak self] id, edits in self?.reviewVoice(id, edits: edits) }
        // Only a user who turned it off has asked for the recordings to go: settings that were
        // lost or reset haven't.
        if Settings.keepVoiceWasChosen { voiceSettingChanged() } else { voiceQueue.async { [voice] in voice.prune() } }
        if Settings.learn, Settings.matchNames { WordChooser.prewarm() }
        hotkeys.start { [weak self] in self?.onChange() }
        clipboard.onChange = { [weak self] in self?.onChange() }
        clipboard.store.retention = Settings.historyRetention
        // Live words without their model would be a switch that does nothing: off until it's here.
        if Settings.livePreview, EngineLocator.previewModel() == nil {
            UserDefaults.standard.set(false, forKey: Settings.Key.livePreview)
        }
        if isEnabled {
            reloadEngine()
            reloadPreview()
            bringWordTaggers()
            if Settings.clipboardHistory { clipboard.start() }
        } else {
            hotkeys.isPaused = true
            hud.hideAll()
        }
        training.start()
    }

    /// Loads the engine chosen in Settings, replacing the current one. When the models it
    /// needs aren't on disk it fetches them first, with the progress in `downloads`, but only if
    /// asked to, or if it was doing so when the app closed: they weigh gigabytes.
    func reloadEngine(fetching: Bool = false) {
        loadGeneration += 1
        let generation = loadGeneration
        engine = nil
        let choice = Settings.engine, whisperModel = Settings.whisperModel, language = Settings.language
        // The model trained on the user's voice, if it is what will be loaded.
        let own = choice.original(whisperModel: whisperModel).flatMap(EngineLocator.tunedModel)
        let missing = ModelCatalog.missing(for: choice, language: language)
        downloads.cancel(engineFetch.filter { !missing.contains($0) })
        engineFetch = missing
        guard missing.isEmpty else {
            engineSlot.unload()
            guard fetching || downloads.wasInterrupted(missing) else {
                engineFetch = []
                status = .noModel
                return
            }
            status = .downloading
            downloads.fetch(missing) { [weak self] failure in
                guard let self, generation == self.loadGeneration else { return }
                if let failure {
                    self.status = failure.cancelled ? .noModel : .failed(failure.message)
                } else {
                    self.announceReady = true
                    self.reloadEngine()
                }
            }
            return
        }
        status = .loading
        engineSlot.load({ try choice.make(whisperModel: whisperModel, language: language, logURL: Log.engineURL) }) { result in
            switch result {
            case let .success((loaded, seconds)):
                Log.write(String(format: "engine: %@ loaded in %.1f s", loaded.name, seconds))
                DispatchQueue.main.async {
                    // The choice changed again while this one loaded: the slot lets go of it.
                    guard generation == self.loadGeneration else { return }
                    self.engine = loaded
                    self.training.follow(self.teachable)
                    self.status = .ready(engine: loaded.name)
                    if self.announceReady {
                        self.announceReady = false
                        self.notify(tr("Modelo descargado: Musita está listo", "Model downloaded: Musita is ready"))
                    }
                    // Small, and not worth holding the engine back for: the next dictation uses it.
                    if EngineLocator.vadModel() == nil {
                        self.downloads.fetch([ModelCatalog.vad]) { _ in }
                    }
                }
            case let .failure(error):
                Log.write("engine: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    guard generation == self.loadGeneration else { return }
                    if let own, let engine = TeachableEngine(modelFile: own.lastPathComponent) {
                        // It loaded for its exam, so something has happened to it since.
                        Log.write("engine: back to the original model until the app opens again")
                        EngineLocator.leavesTunedAside.insert(engine)
                        return self.reloadEngine()
                    }
                    self.announceReady = false
                    self.status = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Turns on something that needs `models`: at once when they are on disk; otherwise once
    /// they are fetched, and the pill says it is ready. If the download fails or is cancelled
    /// nothing changes, so a feature is never on without its model.
    /// - Parameters:
    ///   - feature: its name, for the pill.
    ///   - turnOn: changes the setting; called on the main queue.
    func enable(_ feature: String, needs models: [DownloadableModel], turnOn: @escaping () -> Void) {
        let missing = models.filter { !ModelCatalog.isInstalled($0) }
        guard !missing.isEmpty else { return turnOn() }
        downloads.fetch(missing) { [weak self] failure in
            guard let self else { return }
            if let failure {
                if !failure.cancelled { self.notify(failure.message) }
                return
            }
            turnOn()
            self.notify(tr("\(feature): listo para usar", "\(feature): ready to use"))
        }
    }

    /// Picks up changes made in the settings window.
    func settingsChanged() {
        hotkeys.hotkey = Settings.hotkey
        hud.hint = Self.hint(for: Settings.hotkey)
        hud.restsOnScreen = isEnabled && !isInMeeting
        history.retention = Settings.historyRetention
        clipboard.store.retention = Settings.historyRetention
        if isEnabled, Settings.clipboardHistory { clipboard.start() } else { clipboard.stop() }
        let watchesCalls = isEnabled && Settings.offerCalls
        // Nothing would take the notice back any more.
        if callWatcher.isOn, !watchesCalls {
            declinedCall = nil
            dropCallNotice()
            callCut.goesOn()
        }
        callWatcher.isOn = watchesCalls
        reloadPreview()
        if !Settings.checkNames { nameListener.unload() }
        // Apple's has a file per language, and macOS may have to fetch the new one.
        if let apple = engine as? AppleEngine, apple.language != Settings.language { reloadEngine() }
        bringWordTaggers()
        onChange()
    }

    /// Has macOS bring the word taggers missing for the languages the user dictates in.
    /// - Parameter heard: what was just dictated, which may be in a language nothing else tells.
    private func bringWordTaggers(heard: String? = nil) {
        guard isEnabled, Settings.cleanUp || Settings.takeBack else { return }
        wordTaggers.bring(WordTaggers.languages(chosen: Settings.language, preferred: Locale.preferredLanguages, heard: heard))
    }

    /// Stops listening to the dictation key while Settings waits for a new one to be pressed.
    func pauseHotkey(_ paused: Bool) { hotkeys.isPaused = paused || !isEnabled }

    // MARK: On and off

    /// The menu's switch. Off: whatever is recording is dropped, the key and the clipboard
    /// are left alone and both models leave memory. On: all of it comes back.
    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        Settings.enabled = on
        Log.write(on ? "switched on" : "switched off")
        if on {
            hotkeys.isPaused = false
            callWatcher.isOn = Settings.offerCalls
            hud.restsOnScreen = true
            hud.showIdle()
            if Settings.clipboardHistory { clipboard.start() }
            reloadEngine()
            reloadPreview()
            bringWordTaggers()
        } else {
            if isRecording {
                machine.reset()
                meetingStartedAt = nil
                cancel()
            }
            chat.end()
            browseIndex = nil
            callWatcher.isOn = false
            declinedCall = nil
            dropCallNotice()
            hotkeys.isPaused = true
            clipboard.stop()
            loadGeneration += 1
            engine = nil
            previewEngine = nil
            previewModel = nil
            engineSlot.unload()
            previewSlot.unload()
            nameListener.unload()
            hud.restsOnScreen = false
            hud.hideAll()
        }
        onChange()
    }

    // MARK: Live preview

    /// Loads the light model when the preview is on and there is one; lets go of it when not.
    private func reloadPreview() {
        let wanted = isEnabled && Settings.livePreview ? EngineLocator.previewModel() : nil
        guard wanted != previewModel else { return }
        previewModel = wanted
        previewEngine = nil
        guard let wanted else { return previewSlot.unload() }
        previewSlot.load({ WhisperEngine(model: wanted, vadModel: EngineLocator.vadModel()) }) { [weak self] result in
            switch result {
            case let .success((light, seconds)):
                Log.write(String(format: "preview: %@ loaded in %.1f s", light.name, seconds))
                DispatchQueue.main.async {
                    guard let self, self.previewModel == wanted else { return }
                    self.previewEngine = light
                }
            case let .failure(error):
                Log.write("preview: \(error.localizedDescription)")
            }
        }
    }

    /// Guesses the words of the stretch not yet sent to the main engine, if the last guess is done.
    private func guessTail(of transcript: LiveTranscript) {
        guard isRecording, live === transcript, !previewBusy, let light = previewEngine else { return }
        let from = transcript.sent
        let pending = recorder.samples(from: from)
        guard Audio.seconds(pending) >= 0.5, Audio.mayHoldSpeech(pending, silenceLevel: Self.silenceLevel) else { return }
        previewBusy = true
        let languages = transcript.languages
        previewSlot.async { [weak self] in
            // Only a guess: text in a foreign script is dropped, not heard again.
            var text = (try? light.transcribe(pending, language: languages.language, vocabulary: [])) ?? ""
            if !languages.fits(text) { text = "" }
            DispatchQueue.main.async {
                guard let self else { return }
                self.previewBusy = false
                // The stretch was sent to the main engine meanwhile: this guess is about the past.
                guard self.live === transcript, transcript.sent == from else { return }
                self.preview.tail = TextCleaner.isInvention(text) ? "" : text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.publishLive()
            }
        }
    }

    private func publishLive() {
        let text = preview.text
        guard text != liveText else { return }
        liveText = text
        onLiveText(text)
        if Settings.livePreview, !isInMeeting, isRecording { hud.caption(PreviewText.lastWords(text, 5)) }
    }

    // MARK: Meetings

    /// Starts recording a meeting, or ends the one under way. A meeting is a long hands-free
    /// recording that isn't pasted: its transcript goes to the history and the panel. The pill
    /// stays out of the way; the menu bar icon turns red.
    func toggleMeeting() {
        if isInMeeting {
            // Ended by the user with the call still on: it isn't to start again by itself.
            if let app = callWatcher.current { declinedCall = app }
            machine.reset()
            finish()
            return
        }
        guard isEnabled else { return }
        if chat.isOn { chat.end() }
        if isRecording { return hud.flash(tr("Termina el dictado primero", "Finish the dictation first")) }
        meetingStartedAt = Date()
        machine.reset()
        _ = machine.toggleLocked()
        begin()
        if isRecording {
            // A notice shown meanwhile goes away without leaving the pill behind.
            hud.restsOnScreen = false
            dropCallNotice()
            meetingFollowsCall = callWatcher.current != nil
            callRecorder.start(Settings.callAudio)
        } else {
            meetingStartedAt = nil
        }
        onChange()
    }

    /// A call is recorded after this long, for the user to cancel.
    private static let startPatience = 10.0
    /// After a call the recording goes on for this long, for the user to keep it going.
    private static let endPatience = 10.0

    private func callChanged(_ event: CallWatch.Event) {
        dropCallNotice()
        switch event {
        case let .began(app):
            callCut.goesOn()
            Log.write("call: one started in \(Self.callName(app))" + (isInMeeting ? ", in a meeting" : ""))
            if !isInMeeting, declinedCall != app { offerMeeting(app, notice: callNotice) }
        case let .doubtful(app):
            Log.write("call: the one in \(Self.callName(app)) may be over")
            if isInMeeting { askToEnd(app) }
        case let .ended(app):
            Log.write("call: the one in \(Self.callName(app)) ended")
            if declinedCall == app { declinedCall = nil }
            guard isInMeeting else { return }
            if meetingFollowsCall { endWithCall(app, notice: callNotice) } else { askToEnd(app) }
        }
    }

    /// The meeting may be ending with its call: what is recorded from here on waits. The
    /// microphone's track is counted back from its end, which holds whatever happened to it.
    private func callFellSilent(since: TimeInterval?) {
        guard let since else { return callCut.goesOn() }
        guard isInMeeting, meetingFollowsCall else { return }
        let ago = now - since, rate = Double(Audio.sampleRate)
        callCut.fellSilent(microphone: recorder.count - Int(ago * rate), call: callRecorder.elapsed.map { Int(($0 - ago) * rate) })
    }

    /// Takes back whatever was being asked about a call, or was about to be.
    private func dropCallNotice() {
        callNotice += 1
        banner.hide()
    }

    private static func callName(_ app: String) -> String { AudioProcesses.name(of: app) ?? app }

    /// Says that the call is about to be recorded, once no dictation is under way and the engine
    /// is ready, if it is still on. Unless the user cancels, it is.
    private func offerMeeting(_ app: String, notice: Int) {
        guard notice == callNotice, isEnabled, !isInMeeting else { return }
        guard !isBusy, engine != nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.offerMeeting(app, notice: notice) }
            return
        }
        Log.write("call: saying that it will be transcribed")
        let wait = Int(Self.startPatience)
        showStart(app, tr("Empiezo a transcribir en \(wait) segundos", "Transcribing starts in \(wait) seconds"), countdown: Self.startPatience)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startPatience) { [weak self] in self?.startWithCall(app, notice: notice) }
    }

    private func showStart(_ app: String, _ detail: String, countdown: Double? = nil) {
        let name = AudioProcesses.name(of: app)
        banner.show(name.map { tr("Llamada en \($0)", "Call in \($0)") } ?? tr("Estás en una llamada", "You are in a call"), detail,
                    app: name == nil ? nil : app, action: tr("Empezar ya", "Start now"), countdown: countdown,
                    refusal: tr("Cancelar", "Cancel"), dismiss: { [weak self] in
                        guard let self else { return }
                        Log.write("call: the user doesn't want it transcribed")
                        self.declinedCall = app
                        self.dropCallNotice()
                    }, perform: { [weak self] in
                        guard let self, !self.isInMeeting else { return }
                        Log.write("call: the user starts at once")
                        // Takes the notice back, unless a dictation has to finish first.
                        self.toggleMeeting()
                    })
    }

    /// Nobody cancelled: records the call, unless it seems to be over already. A dictation under
    /// way is let finish.
    private func startWithCall(_ app: String, notice: Int, saidWhy: Bool = false) {
        guard notice == callNotice, isEnabled, !isInMeeting else { return }
        guard !isBusy, engine != nil, !callWatcher.isSilent else {
            if isRecording, !saidWhy { showStart(app, tr("Empiezo a transcribir cuando acabes de dictar", "Transcribing starts when you finish dictating")) }
            let said = saidWhy || isRecording
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.startWithCall(app, notice: notice, saidWhy: said) }
            return
        }
        Log.write("call: transcribing it, as nobody cancelled")
        toggleMeeting()
        // It couldn't, and the pill has said why.
        if !isInMeeting { dropCallNotice() }
    }

    /// Ends the meeting in a moment, unless the user says to go on.
    private func endWithCall(_ app: String, notice: Int) {
        callCut.ended()
        Log.write("call: saying that the meeting ends with it")
        banner.show(tr("Llamada terminada", "Call over"),
                    tr("Dejo de grabar en \(Int(Self.endPatience)) segundos", "Recording stops in \(Int(Self.endPatience)) seconds"),
                    app: AudioProcesses.name(of: app) == nil ? nil : app, action: tr("Seguir", "Keep going"),
                    countdown: Self.endPatience) { [weak self] in
            guard let self else { return }
            self.dropCallNotice()
            self.meetingFollowsCall = false
            self.callCut.goesOn()
            Log.write("call: the meeting goes on")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.endPatience) { [weak self] in
            guard let self, notice == self.callNotice, self.isInMeeting else { return }
            Log.write("call: ending the meeting with it")
            self.toggleMeeting()
        }
    }

    /// The call may be over, or the meeting be about more than it: asks.
    private func askToEnd(_ app: String) {
        Log.write("call: asking whether the meeting is over")
        banner.show(tr("¿Ha terminado la reunión?", "Is the meeting over?"), tr("Musita sigue grabando", "Musita is still recording"),
                    app: AudioProcesses.name(of: app) == nil ? nil : app, action: tr("Dejar de grabar", "Stop recording"),
                    dismiss: { Log.write("call: the meeting goes on") }, perform: { [weak self] in
                        guard let self, self.isInMeeting else { return }
                        self.toggleMeeting()
                    })
    }

    /// Says that only the microphone is being recorded; a click opens the permission it may lack.
    private func warnAboutCall(_ text: String) {
        guard isInMeeting else { return }
        hud.alert(text, action: tr("Ver permiso", "See permission"), seconds: 10) { [weak self] in
            self?.hud.showIdle()
            NSWorkspace.shared.open(CallRecorder.permissionPage)
        }
    }

    // MARK: The clipboard

    /// ⌘ + an arrow: steps through the clipboard history in the pill; letting go of ⌘ pastes it.
    private func browse(_ step: Int) {
        chatKeyIsAlone = false
        guard isEnabled, !isInMeeting, !chat.isOn else { return }
        let items = clipboard.store.items
        guard !items.isEmpty else { return hud.flash(tr("El portapapeles está vacío", "The clipboard is empty")) }
        if let index = browseIndex {
            browseIndex = min(max(index + step, 0), items.count - 1)
        } else {
            // The key started a dictation on its way down: this is browsing, not talking.
            if machine.isRecording {
                machine.reset()
                cancel()
            }
            // The newest is what ⌘V pastes anyway; ← starts at the one before it.
            browseIndex = step > 0 ? min(1, items.count - 1) : 0
        }
        let index = browseIndex ?? 0
        hud.hold("\(index + 1)/\(items.count)  ·  \(items[index].summary)")
    }

    private func pasteClip(at index: Int) {
        let items = clipboard.store.items
        guard index < items.count else { return hud.showIdle() }
        clipboard.restore(items[index])
        hud.showIdle()
        // ⌘ is still on its way up in the app in front; ⌘V after it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { Paster.pasteClipboard() }
        Log.write("clipboard: pasted item \(index + 1) of \(items.count)")
    }

    private static func hint(for hotkey: Hotkey) -> String { tr("Haz clic o mantén \(hotkey.keyCap) para dictar", "Click or hold \(hotkey.keyCap) to dictate") }

    /// Starts or finishes a hands-free dictation (the pill's and the menu's way in, without the key).
    func toggleHandsFree() {
        guard isEnabled, !isInMeeting, !chat.isOn else { return }
        let action = machine.toggleLocked()
        perform(action)
        if action == .start, isRecording { hud.showRecording(handsFree: true) }
    }

    /// Pastes the most recent dictation again, wherever the cursor is now.
    func pasteLast() {
        guard let last = history.items.first else { return hud.flash(tr("Aún no has dictado nada", "Nothing dictated yet")) }
        report(Paster.deliver(last.text))
    }

    func removeFromHistory(_ id: UUID) {
        history.remove(id: id)
        onChange()
    }

    func clearHistory() {
        history.clear()
        onChange()
    }

    /// How long quitting waits for the engines to finish what they are doing. A load can take
    /// several seconds, the first time a model's GPU code is compiled.
    private static let quitPatience = 2.0

    /// Saves what is pending and lets go of the engines.
    /// - Returns: whether they are all gone. If not, one is still loading or transcribing, and
    ///   the process can't end through `exit`: ggml would abort it.
    func quit() -> Bool {
        training.quit()
        chat.end()
        watcher.end()
        voiceQueue.sync {}
        ducker.restore(atOnce: true)
        _ = recorder.stop()
        let slots = [engineSlot, previewSlot, nameListener.slot, speakerListener.slot]
        slots.forEach { $0.close() }
        let deadline = DispatchTime.now() + Self.quitPatience
        return slots.allSatisfy { $0.wait(until: deadline) }
    }

    // MARK: Chat

    private func makeChat() -> ChatMode {
        let chat = ChatMode(hud: hud, hotkeys: hotkeys, slot: engineSlot, ducker: ducker)
        chat.engine = { [weak self] in self?.engine }
        chat.onChange = { [weak self] in self?.onChange() }
        chat.onEnd = { [weak self] why in
            guard let self, self.isEnabled else { return }
            if let why { self.hud.flash(why, seconds: 4) } else { self.rest() }
        }
        chat.onSent = { [weak self] text, seconds, engine in
            guard let self else { return }
            self.history.add(Dictation(text: text, audioSeconds: seconds, engine: engine, app: "Claude"))
            self.lastDictation = Date()
            self.onChange()
        }
        return chat
    }

    /// Starts a spoken conversation with Claude, or ends the one under way.
    func toggleChat() {
        if chat.isOn { return chat.end() }
        guard isEnabled, !isInMeeting else { return }
        guard !isBusy else { return hud.flash(tr("Termina el dictado primero", "Finish the dictation first")) }
        guard canListen() else { return }
        let claude = NSRunningApplication.runningApplications(withBundleIdentifier: ChatMode.appID).first
        guard ControlAccess.current == .allApps || ControlAccess.covers(claude) else {
            hud.flash(tr("Para la charla, deja que Musita pegue por ti: Ajustes → General", "To chat, let Musita paste for you: Settings → General"), seconds: 4)
            return
        }
        // What was dictated before is learned from now: the chat uses the same box.
        watcher.end()
        chat.start()
    }

    // MARK: Dictation

    private func perform(_ action: HotkeyStateMachine.Action) {
        switch action {
        case .none:
            break
        case .start:
            begin()
        case .finish:
            finish()
        case .cancel:
            cancel()
        case .lock:
            Log.write("dictation: locked hands-free by a double tap")
            hud.showRecording(handsFree: true)
            if warnedDeadInput { warnDeadInput() }
        case .awaitSecondTap:
            DispatchQueue.main.asyncAfter(deadline: .now() + machine.doubleTapWindow + 0.02) { [weak self] in
                guard let self else { return }
                self.perform(self.machine.expire(at: self.now))
            }
        }
    }

    /// Whether there is an engine and a microphone to listen with; if not, says why.
    private func canListen() -> Bool {
        guard let why = whyNotListening else { return true }
        if case .loading = status { hud.flash(why) } else { hud.flash(why, seconds: 3) }
        return false
    }

    private var whyNotListening: String? {
        guard engine != nil else {
            switch status {
            case let .failed(why): return why
            case .noModel: return tr("Falta el modelo: descárgalo desde la ventana de Musita", "No model yet: download it from Musita's window")
            case .downloading:
                let line = downloads.job(any: Settings.missingModels)?.line
                return tr("Descargando el modelo… \(line ?? "")", "Downloading the model… \(line ?? "")")
            default: return tr("El modelo aún se está cargando…", "Model still loading…")
            }
        }
        return AVCaptureDevice.authorizationStatus(for: .audio) == .denied ? tr("El acceso al micrófono está desactivado", "Microphone access is off") : nil
    }

    private func begin() {
        // The field the last dictations went into is looked at once more: if the user moved
        // on, what they fixed is learned before this one, and the pill says so after it.
        isStarting = true
        watcher.refresh()
        // A dictation still waiting for a pick isn't pasted while a key is held for the next
        // one (⌘V would arrive with it); it goes to the history, where ⌃⌘V pastes it.
        if choice != nil { pick(.dismiss) }
        isStarting = false
        guard canListen() else { return machine.reset() }
        practice?.stop()
        recordingID += 1
        callCut = CallCut()
        let id = recordingID
        lastDictation = Date()
        loudest = 0
        warnedDeadInput = false
        // The last dictation's closing sound, if this one follows at once.
        Chime.silence()
        // Not in a meeting: it would turn down the people in the call.
        let lowersVolume = Settings.lowerVolume && !isInMeeting
        var isPlaying = false
        recorder.start(deviceUID: Settings.inputDeviceUID, beforeOpening: {
            if lowersVolume { isPlaying = VolumeDucker.isSomethingPlaying }
        }, onOpen: { [weak self] failure in
            if let failure { self?.microphoneFailed(failure, id: id) } else { self?.watchForDeadInput(id: id) }
        }, onFirstAudio: { [weak self] in
            // The sound says the microphone is listening, so it waits until it is.
            guard let self, self.isRecording, self.recordingID == id else { return }
            // Not before the microphone is open, when a Bluetooth headset is done changing mode.
            if lowersVolume {
                self.loweredVolume = true
                self.ducker.lower(isPlaying: { isPlaying })
            }
            if Settings.sounds { self.recorder.expectChime() }
            self.play(.start)
        })
        // The language model dozes off when idle; wake it while the user speaks.
        if Settings.learn, Settings.matchNames { WordChooser.prewarm() }
        if !isInMeeting {
            FocusedElement.wake()
            if Self.writingHere.style != .asIs { Restyler.prewarm() }
        }
        isRecording = true
        if isInMeeting { hud.hideAll() } else { hud.showRecording(handsFree: false) }
        startLiveTranscript(id: id)

        let longest = isInMeeting ? Self.longestMeetingSeconds : Self.longestSeconds
        DispatchQueue.main.asyncAfter(deadline: .now() + longest) { [weak self] in
            guard let self, self.isRecording, self.recordingID == id else { return }
            self.machine.reset()
            self.finish()
        }
    }

    /// The microphone couldn't be opened: drops the recording, if it is still waiting for it, and
    /// says why.
    private func microphoneFailed(_ failure: Error, id: Int) {
        let why = failure.localizedDescription
        Log.write("recording: \(why)")
        guard isEnabled, recordingID == id else { return }
        if isRecording {
            machine.reset()
            meetingStartedAt = nil
            cancel(because: why)
        } else if browseIndex == nil, choice == nil {
            hud.flash(why, seconds: 3)
        }
    }

    /// Once the microphone is open: a muted, unplugged or wrongly chosen one gives zeros, or
    /// nothing at all.
    private func watchForDeadInput(id: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deadInputSeconds) { [weak self] in
            guard let self, self.isRecording, self.recordingID == id, self.loudest < AudioInputs.deadLevel else { return }
            self.warnedDeadInput = true
            Log.write("recording: no audio from the microphone")
            self.warnDeadInput()
        }
    }

    /// Says the microphone gives no audio; a click stops the dictation, though not a meeting, and
    /// shows the inputs.
    private func warnDeadInput() {
        let name = AudioInputs.current(preferring: Settings.inputDeviceUID)?.name
        let text = name.map { tr("No llega audio de «\($0)»", "No audio from “\($0)”") }
            ?? tr("No llega audio del micrófono", "No audio from the microphone")
        hud.alert(text, action: tr("Revisar entrada", "Check input")) { [weak self] in
            guard let self else { return }
            // A meeting goes on: the call may be heard all the same.
            if self.isRecording, !self.isInMeeting {
                self.machine.reset()
                self.cancel()
            } else {
                self.hud.showIdle()
            }
            self.onCheckInput()
        }
    }

    /// - Parameter why: what went wrong, for the pill to say.
    private func cancel(because why: String? = nil) {
        stopLiveTranscript()
        speakerListener.drop()
        restoreVolume()
        _ = recorder.stop()
        callRecorder.stop()
        hud.restsOnScreen = isEnabled
        isRecording = false
        if let why { hud.flash(why, seconds: 3) } else { rest() }
    }

    /// Before the microphone closes: a Bluetooth headset recording leaves its call mode then,
    /// and a fade across the change would end up on the wrong volume.
    private func restoreVolume() {
        // With nothing to put back the system is asked nothing: while a microphone opens it may not answer.
        guard loweredVolume else { return }
        loweredVolume = false
        let input = AudioInputs.current(preferring: Settings.inputDeviceUID)
        ducker.restore(atOnce: input?.isBluetooth == true && VolumeDucker.outputIsBluetooth)
    }

    // MARK: Transcribing while recording

    /// One recording's pieces, as they are cut and transcribed. `sent` is touched on the main
    /// queue, like `carried`; the rest only on the engine queue, which takes the pieces in order.
    private final class LiveTranscript {
        let id: Int
        let engine: Transcriber
        let voiceDetector: VoiceDetector?
        /// The language asked of the engine, and what to do when it answers in another.
        let languages: LanguageGuard
        let vocabulary: [String]
        /// Samples already cut off and sent.
        var sent = 0
        /// The same of the call's audio, in a meeting.
        var sentOfCall = 0
        /// When the microphone gave its first audio, in seconds of the call's recording.
        var microphoneStart = 0.0
        /// Keeps the call heard through speakers out of the user's side.
        var gate = EchoGate()
        var pieces = 0
        /// What was said into the microphone.
        var parts: [String] = []
        /// Whether an unfinished sentence waits for the next piece. Not in a meeting: a call's
        /// pieces are turns of two sides, each with its time.
        let carries: Bool
        /// The unfinished sentence at the end of the last piece, to be heard with the next.
        var carry = SentenceCarry()
        /// Its length in seconds, for cutting the next piece.
        var carried = 0.0
        /// The text kept of the last piece, to show once the held words are in the next one.
        var lastKept: (number: Int, text: String)?
        /// In a meeting, what each side said and when.
        var said: [CallTranscript.Part] = []
        /// Whether the people in the meeting are told apart, which takes when each word was said.
        var tellsSpeakers = false
        /// In a meeting, the language it is in; on the engine queue.
        var spoken: SpokenLanguage?
        /// Whether to listen for vowels drawn out, and the ones found so far.
        let findsDrawnOut: Bool
        var stretches: [DrawnOut.Stretch] = []
        var failure: Error?
        /// Each piece's text as it is settled, by number, on the engine queue.
        var onPiece: (Int, String) -> Void = { _, _ in }
        /// Each part's text and the audio it is in, by its place in `parts`, on the engine queue.
        var onPart: (Int, String, [Float]) -> Void = { _, _, _ in }
        /// The parts whose names were put right, by their place, and the checks still under way.
        /// On the main queue.
        var renamed: [Int: String] = [:]
        var checks = 0
        var onChecked: (() -> Void)?

        init(id: Int, engine: Transcriber, voiceDetector: VoiceDetector?, languages: LanguageGuard, vocabulary: [String], findsDrawnOut: Bool, carries: Bool) {
            self.id = id
            self.findsDrawnOut = findsDrawnOut
            self.carries = carries
            self.engine = engine
            self.voiceDetector = voiceDetector
            self.languages = languages
            self.vocabulary = vocabulary
        }
    }

    private func startLiveTranscript(id: Int) {
        guard let engine else { return }
        let dictionary = PersonalDictionary(contentsOf: Settings.dictionaryURLs)
        if voiceDetector == nil { voiceDetector = .installed() }
        let transcript = LiveTranscript(id: id, engine: engine, voiceDetector: voiceDetector,
                                        languages: LanguageGuard(language: Settings.language, preferred: Locale.preferredLanguages),
                                        vocabulary: engine.usesVocabulary ? dictionary.vocabulary : [],
                                        findsDrawnOut: !isInMeeting && Settings.listensForDrawnOut, carries: !isInMeeting)
        if isInMeeting {
            transcript.spoken = SpokenLanguage()
            transcript.tellsSpeakers = speakerListener.begin()
        }
        transcript.onPiece = { [weak self] number, text in
            DispatchQueue.main.async {
                guard let self, self.live === transcript else { return }
                self.preview.settle(number, text)
                self.publishLive()
            }
        }
        // Whisper as the main engine has nobody to ask: it would only hear the same again.
        if Settings.checkNames, !engine.usesVocabulary, !isInMeeting, EngineLocator.namesModel() != nil {
            let check = NameCheck(vocabulary: dictionary.vocabulary, learned: learned.pairs)
            transcript.onPart = { [weak self] index, text, sound in
                // What the dictionary fixes by itself is no doubt.
                let text = dictionary.apply(to: text)
                DispatchQueue.main.async { self?.checkNames(in: text, sound, part: index, of: transcript, with: check) }
            }
        }
        live = transcript
        chunkTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sendReadyPiece(of: transcript) }
        RunLoop.main.add(timer, forMode: .common)
        chunkTimer = timer
        preview = PreviewText()
        previewTimer?.invalidate()
        if Settings.livePreview {
            let guess = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in self?.guessTail(of: transcript) }
            RunLoop.main.add(guess, forMode: .common)
            previewTimer = guess
        }
    }

    private func stopLiveTranscript() {
        chunkTimer?.invalidate()
        chunkTimer = nil
        previewTimer?.invalidate()
        previewTimer = nil
        live = nil
        preview = PreviewText()
        liveText = ""
        onLiveText("")
        hud.caption(nil)
    }

    /// Sends the next piece to the engine once it ends at a pause (or has grown as long as a
    /// piece may be), so at the end of a long dictation only the last piece is left to do.
    private func sendReadyPiece(of transcript: LiveTranscript) {
        guard isRecording, live === transcript else { return }
        if isInMeeting { sendReadyPieceOfCall(of: transcript) }
        var pending = callCut.ready(recorder.samples(from: transcript.sent), from: transcript.sent, of: .me)
        if let heard = recorder.startedAt.flatMap(callRecorder.seconds(at:)) { transcript.microphoneStart = heard }
        let start = transcript.microphoneStart + Double(transcript.sent) / Double(Audio.sampleRate)
        let call = isInMeeting ? callRecorder.levels : [], frame = Int(start * 50)
        if !call.isEmpty {
            // Only as far as the call is known.
            pending = Array(pending.prefix(max(0, call.count - frame) * Audio.sampleRate / 50))
        }
        let heard = pending
        if !call.isEmpty { pending = transcript.gate.clean(heard, call: call, from: frame) }
        guard let cut = (callRecorder.isHearing ? Chunker.turns : chunker).cut(pending, carried: transcript.carried) else { return }
        if !call.isEmpty { transcript.gate.learn(heard[..<cut], call: call, from: frame) }
        transcript.sent += cut
        transcript.pieces += 1
        preview.cut()
        // A meeting keeps only what is still to transcribe.
        if isInMeeting { recorder.discard(upTo: transcript.sent) }
        let piece = Array(pending[..<cut]), number = transcript.pieces
        if isInMeeting { speakerListener.hear(piece, from: .me, at: start) }
        engineSlot.async { Self.transcribe(piece, number: number, from: .me, at: start, into: transcript) }
    }

    /// The same with what the others say.
    private func sendReadyPieceOfCall(of transcript: LiveTranscript) {
        let pending = callCut.ready(callRecorder.samples(from: transcript.sentOfCall), from: transcript.sentOfCall, of: .others)
        guard let cut = Chunker.turns.cut(pending) else { return }
        let start = Double(transcript.sentOfCall) / Double(Audio.sampleRate)
        transcript.sentOfCall += cut
        transcript.pieces += 1
        preview.insert()
        callRecorder.discard(upTo: transcript.sentOfCall)
        let piece = Array(pending[..<cut]), number = transcript.pieces
        speakerListener.hear(piece, from: .others, at: start)
        engineSlot.async { Self.transcribe(piece, number: number, from: .others, at: start, into: transcript) }
    }

    /// Transcribes one piece, with the sentence the one before left unfinished, and keeps its
    /// text up to its own last sentence. On the engine queue.
    /// - Parameters:
    ///   - side: who is heard in it.
    ///   - start: where it starts in the recording, in seconds.
    ///   - isLast: nothing comes after it, so nothing is held back.
    private static func transcribe(_ piece: [Float], number: Int, from side: CallTranscript.Side, at start: Double,
                                   isLast: Bool = false, into transcript: LiveTranscript) {
        let keepsAll = isLast || !transcript.carries
        guard transcript.failure == nil else { return }
        let started = Date()
        // Long pauses would only cost the engine time (and tempt it to invent words).
        let (speech, kept) = SilenceTrimmer().cut(transcript.carry.audio + piece)
        // Silence, or a click: the engine would invent a word, often in another language.
        guard Audio.mayHoldSpeech(speech, silenceLevel: silenceLevel) else { return transcript.onPiece(number, "") }
        // A breath, a key, a knock: loud enough, but the engine would write "Thank you." for it.
        guard transcript.voiceDetector?.mayHoldVoice(speech) ?? true else {
            Log.write(String(format: "dictation: piece %d, %.1f s of audio with no voice in it", number, Audio.seconds(piece)))
            return transcript.onPiece(number, "")
        }
        do {
            var foreign = 0, words: [TimedWord] = []
            let isShort = Audio.seconds(speech) < SpokenLanguage.short
            let text = try transcript.languages.transcribe(likely: isShort ? transcript.spoken?.usual : nil) { language in
                let heard = try transcript.engine.hearAddresses(speech, language: language, vocabulary: transcript.vocabulary,
                                                                timings: transcript.findsDrawnOut || transcript.tellsSpeakers || !keepsAll)
                if !transcript.languages.fits(heard.text) { foreign += 1 }
                words = heard.words
                return heard.text
            }
            if foreign > 0 {
                Log.write("dictation: piece \(number) came back in another writing system, " + (text.isEmpty ? "dropped" : "heard again in '\(transcript.languages.retry ?? "")'"))
            }
            let heard = TextCleaner.isInvention(text) || text.isEmpty ? Heard(text: "") : Heard(text: text, words: words)
            let (settled, sound) = transcript.carry.settle(heard, in: speech, isLast: keepsAll)
            let carried = transcript.carry.seconds
            DispatchQueue.main.async { transcript.carried = carried }
            if !settled.text.isEmpty {
                if !isShort { transcript.spoken?.heard(settled.text) }
                if transcript.findsDrawnOut {
                    transcript.stretches += DrawnOut.shifted(DrawnOut.stretches(in: sound, words: settled.words),
                                                             after: transcript.parts.joined(separator: " "))
                }
                if side == .me {
                    transcript.parts.append(settled.text)
                    transcript.onPart(transcript.parts.count - 1, settled.text, sound)
                }
                transcript.said.append(.init(side, piece: piece, at: start, kept: kept, heard: settled))
            }
            // The preview shows the held words too, until they come back in the next piece.
            if let last = transcript.lastKept { transcript.onPiece(last.number, last.text) }
            transcript.lastKept = transcript.carries ? (number, settled.text) : nil
            transcript.onPiece(number, [settled.text, transcript.carry.text].filter { !$0.isEmpty }.joined(separator: " "))
            Log.write(String(format: "dictation: piece %d%@, %.1f s of audio (%.1f s after pauses), %.2f s to transcribe",
                             number, side == .others ? " (the call)" : "", Audio.seconds(piece), Audio.seconds(speech), Date().timeIntervalSince(started)))
        } catch {
            transcript.failure = error
        }
    }

    /// Asks Whisper about the words of a part that may be a misheard name, and puts right those
    /// it hears as one. While the dictation goes on this costs no wait: only the last part's does.
    private func checkNames(in text: String, _ sound: [Float], part: Int, of transcript: LiveTranscript, with check: NameCheck) {
        let doubts = check.doubts(in: text, isWord: Speller.isWord)
        guard !doubts.isEmpty else { return }
        let started = Date()
        transcript.checks += 1
        nameListener.hear(sound, names: check.vocabulary, language: transcript.languages.language) { second in
            let settled = check.settle(doubts, in: text, second: second ?? "")
            if settled != text { transcript.renamed[part] = settled }
            Log.write(String(format: "names: a piece in doubt, %@ in %.2f s",
                             second == nil ? "not checked" : settled == text ? "left as it was" : "put right", Date().timeIntervalSince(started)))
            transcript.checks -= 1
            if transcript.checks == 0 { transcript.onChecked?() }
        }
    }

    /// Calls `then` once the names of a finished dictation are checked, or have taken too long.
    private func whenNamesAreChecked(_ transcript: LiveTranscript, then: @escaping () -> Void) {
        guard transcript.checks > 0 else { return then() }
        var pending: (() -> Void)? = then
        let go = {
            let next = pending
            pending = nil
            next?()
        }
        transcript.onChecked = go
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.namesPatience) {
            if pending != nil { Log.write("names: not waited for") }
            go()
        }
    }

    private func finish() {
        let dropped = recorder.dropped
        restoreVolume()
        let samples = recorder.stop()
        let transcript = live
        let meeting = meetingStartedAt
        let callSeconds = callRecorder.elapsed ?? 0, callCut = callCut
        let microphoneStart = recorder.startedAt.flatMap(callRecorder.seconds(at:))
        var (callTail, callLevels) = callRecorder.stop(from: transcript?.sentOfCall ?? 0)
        meetingStartedAt = nil
        // An offer made during a dictation outlives it.
        if meeting != nil { dropCallNotice() }
        hud.restsOnScreen = isEnabled
        stopLiveTranscript()
        isRecording = false
        // The microphone may have given nothing while the call was heard.
        var seconds = max(Double(dropped + samples.count) / Double(Audio.sampleRate), callSeconds)
        if meeting != nil, let end = callCut.end { seconds = min(seconds, Double(end) / Double(Audio.sampleRate)) }
        guard let transcript, seconds >= Self.shortestSeconds else {
            speakerListener.drop()
            return hud.showIdle()
        }
        // A meeting's early pieces are gone from `samples`; their text is in the transcript.
        if meeting == nil {
            let peak = Audio.peakLevel(samples)
            guard peak >= AudioInputs.deadLevel else {
                Log.write(String(format: "recording: %.1f s and no audio from the microphone", seconds))
                return warnDeadInput()
            }
            guard peak >= Self.silenceLevel else {
                return hud.flash(tr("No se ha oído nada", "Heard nothing"))
            }
        }
        play(.stop)
        hud.showTranscribing(audioSeconds: seconds)

        let engine = transcript.engine
        let dictionary = PersonalDictionary(contentsOf: Settings.dictionaryURLs)
        let snippets = Snippets.load(Settings.snippetsURL)
        let cleaner = TextCleaner(removeFillers: Settings.cleanUp, spokenCommands: Settings.cleanUp, takesBack: Settings.takeBack)
        let start = transcript.sent - dropped
        var tail = start < samples.count ? Array(samples[max(0, start)...]) : []
        let tailStart = (microphoneStart ?? transcript.microphoneStart) + Double(transcript.sent) / Double(Audio.sampleRate)
        if meeting != nil {
            // What was recorded after the call ended isn't part of the meeting.
            tail = callCut.rest(tail, from: transcript.sent, of: .me)
            callTail = callCut.rest(callTail, from: transcript.sentOfCall, of: .others)
            tail = transcript.gate.clean(tail, call: callLevels, from: Int(tailStart * 50))
            speakerListener.hear(tail, from: .me, at: tailStart)
            speakerListener.hear(callTail, from: .others, at: Double(transcript.sentOfCall) / Double(Audio.sampleRate))
        }
        let ended = Date()
        isTranscribing = true
        engineSlot.async {
            // The pieces before it are done by now: the queue takes them in order.
            Self.transcribe(tail, number: transcript.pieces + 1, from: .me, at: tailStart, isLast: true, into: transcript)
            if !callTail.isEmpty {
                Self.transcribe(callTail, number: transcript.pieces + 2, from: .others,
                                at: Double(transcript.sentOfCall) / Double(Audio.sampleRate), isLast: true, into: transcript)
            }
            // Words still held back only if the end of the recording was too quiet to be heard.
            let parts = transcript.parts + [transcript.carry.text], failure = transcript.failure
            let stretches = transcript.stretches, said = transcript.said
            let took = Date().timeIntervalSince(ended)
            DispatchQueue.main.async { self.whenNamesAreChecked(transcript) { self.speakerListener.finish { turns in
                self.isTranscribing = false
                self.lastDictation = Date()
                func joined(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: " ") }
                let result: Result<String, Error> = failure.map { .failure($0) } ?? .success(joined(parts))
                if case let .success(raw) = result { self.bringWordTaggers(heard: raw) }
                switch result {
                case let .success(raw) where meeting != nil:
                    let text = Self.meetingText(raw, said: said, turns: turns, cleaner: cleaner, dictionary: dictionary)
                    Log.write(String(format: "meeting: %.0f s of audio in %d pieces, %d characters", seconds, transcript.pieces + 1, text.count))
                    self.endMeeting(text, startedAt: meeting!, seconds: seconds, engine: engine.name)
                case let .success(raw):
                    // `raw` stays as the engine wrote it, for training and for what the user fixes.
                    let named = joined(parts.indices.map { transcript.renamed[$0] ?? parts[$0] })
                    let cleaned = dictionary.apply(to: cleaner.clean(named))
                    let text = Snippets.apply(snippets, to: cleaned)
                    var literal = cleaner
                    literal.takesBack = false
                    let tookBack = literal.clean(named) != cleaner.clean(named)
                    if tookBack { Log.write("dictation: a correction said aloud, applied") }
                    // A snippet puts in words that weren't said, and a correction leaves out some
                    // that were: no use for training.
                    let audio = Settings.keepVoice && text == cleaned && !tookBack && !text.isEmpty && dropped == 0 ? samples : nil
                    Log.write(String(format: "dictation: %.1f s of audio in %d pieces, %.2f s to finish after release, %d characters",
                                     seconds, transcript.pieces + 1, took, text.count))
                    let resolving = Date()
                    self.isResolving = true
                    self.resolve(text) { text in
                        self.isResolving = false
                        if !text.isEmpty {
                            self.timed(LatencySample(engine: engine.name, audioSeconds: seconds,
                                                     waitSeconds: Date().timeIntervalSince(ended),
                                                     choosingSeconds: Date().timeIntervalSince(resolving)))
                        }
                        let kept = audio.flatMap { self.keepVoice(VoiceSample(engine: engine.name, language: transcript.languages.language,
                                                                             heard: raw, pasted: text, audio: $0)) }
                        // How this app is written in. The recording is kept with the plain words.
                        let writing = Self.writingHere
                        if writing.drawnOut, !stretches.isEmpty { Log.write("dictation: \(stretches.count) vowel(s) drawn out") }
                        self.restyle(text, writing.style, drawnOut: writing.drawnOut ? stretches : []) { written, isRewrite, paste in
                            self.deliver(written, audioSeconds: seconds, engine: engine.name, heard: raw, voice: kept,
                                         paste: paste, isRewrite: isRewrite)
                        }
                    }
                case let .failure(error):
                    Log.write("dictation: \(error.localizedDescription)")
                    self.hud.flash(error.localizedDescription, seconds: 3)
                    // Cohere Transcribe may be left in a bad state; a reload clears it.
                    if engine is TranscribeCppEngine { self.reloadEngine() }
                }
            } } }
        }
    }

    /// A meeting's text: as it was said if only the microphone heard anything, or a line per turn
    /// when there was a call or its people are told apart. In a call those are the others, as the
    /// microphone is the user's; in a room, everybody the microphone heard.
    private static func meetingText(_ raw: String, said: [CallTranscript.Part], turns: SpeakerListener.Turns,
                                    cleaner: TextCleaner, dictionary: PersonalDictionary) -> String {
        var cleaner = cleaner
        // A meeting is written down as it was said.
        cleaner.takesBack = false
        let side: CallTranscript.Side = said.contains { $0.side == .others } ? .others : .me
        let told = CallTranscript.telling(side, by: turns[side] ?? [], in: said)
        guard side == .others || told.contains(where: { $0.speaker != nil }) else { return dictionary.apply(to: cleaner.clean(raw)) }
        // A line is a turn here, and "new line" said in a call isn't an order.
        cleaner.spokenCommands = false
        let parts = told.compactMap { part -> CallTranscript.Part? in
            var part = part
            part.text = dictionary.apply(to: cleaner.clean(part.text))
            return part.text.isEmpty ? nil : part
        }
        return CallTranscript.text(parts, me: tr("Tú", "You"), others: tr("Los demás", "Others"),
                                   person: { tr("Persona \($0)", "Person \($0)") })
    }

    private func endMeeting(_ text: String, startedAt: Date, seconds: Double, engine: String) {
        hud.showIdle()
        guard !text.isEmpty else { return hud.flash(tr("La reunión no tiene texto", "The meeting has no text")) }
        var dictation = Dictation(date: startedAt, text: text, audioSeconds: seconds, engine: engine, app: tr("Reunión", "Meeting"))
        dictation.isMeeting = true
        history.add(dictation)
        onChange()
        onMeetingText(text)
        hud.flash(tr("Reunión transcrita: está en el historial", "Meeting transcribed: it's in the history"), seconds: 4)
    }

    // MARK: Performance

    /// Keeps how long the user waited, and when dictating has become slow on this Mac, points
    /// once at the settings that would speed it up.
    private func timed(_ sample: LatencySample) {
        // Under a few hundredths, nothing was in doubt and the language model wasn't asked.
        var sample = sample
        if sample.choosingSeconds < 0.05 { sample.choosingSeconds = 0 }
        performance.add(sample)
        onChange()
        let summary = performance.summary(engine: sample.engine)
        guard summary.isEnough, PerformanceTier(wait: summary.medianWait) == .light else { return }
        let setup = Settings.performanceSetup(
            engine: sample.engine, cohereInstalled: (try? EngineLocator.cohereModel().get()) != nil,
            whisperModels: EngineLocator.whisperModels().map(\.lastPathComponent),
            languageModelAvailable: WordChooser.modelIsAvailable)
        let advice = PerformanceAdvisor.advise(setup, summary: summary, machine: .current)
        let skip = Settings.settledSuggestions.union(Settings.announcedSuggestions)
        let fresh = advice.suggestions.filter { $0.speedsUp && !skip.contains($0.id) }
        guard !fresh.isEmpty else { return }
        Settings.announcedSuggestions.formUnion(fresh.map(\.id))
        Log.write(String(format: "performance: median wait %.2f s over %d dictations, %d suggestion(s)",
                         summary.medianWait, summary.count, fresh.count))
        let wait = PerformanceAdvisor.seconds(summary.medianWait)
        // After the paste has been seen to land.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.notify(tr("Dictar tarda \(wait): mira Ajustes → Voz para ir más rápido",
                            "Dictation takes \(wait): see Settings → Voice to speed it up"))
        }
    }

    private func deliver(_ text: String, audioSeconds: Double, engine: String, heard: String, voice: UUID?,
                         paste: Bool, isRewrite: Bool) {
        guard !text.isEmpty else { return hud.flash(tr("No se ha oído nada", "Heard nothing")) }
        let app = NSWorkspace.shared.frontmostApplication
        let ours = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        history.add(Dictation(text: text, audioSeconds: audioSeconds, engine: engine,
                              app: ours ? nil : app?.localizedName))
        onChange()
        guard paste else {
            if !isRecording { hud.flash(tr("Sin pegar · ⌃⌘V lo pega", "Not pasted · ⌃⌘V pastes it"), seconds: 2.5) }
            return
        }
        // A space after, so the next dictation doesn't run into this one.
        let outcome = Paster.deliver(text.hasSuffix("\n") ? text : text + " ")
        report(outcome)
        // What is fixed in a rewrite says nothing about how the engine heard the user.
        if Settings.learn, !ours, !isRewrite, outcome == .pasted || outcome == .pastedAndKept {
            watch(text, heard: heard, voice: voice, waits: [0.4, 0.8, 1.5, 2.5])
        }
    }

    /// Follows the dictation just pasted, to see what the user fixes in it. An app busy taking
    /// in the paste may not say which field has the focus, so it is asked a few times.
    private func watch(_ text: String, heard: String, voice: UUID?, waits: [Double]) {
        guard let wait = waits.first else { return Log.write("learning: the field can't be read, this dictation isn't watched") }
        let id = recordingID
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, !self.isRecording, self.recordingID == id else { return }
            if self.watcher.begin(pasted: text, heard: heard, id: voice) { return }
            self.watch(text, heard: heard, voice: voice, waits: Array(waits.dropFirst()))
        }
    }

    // MARK: Keeping the voice for training

    /// Saves a dictation at once; its fixes are added when they are known (`reviewVoice`).
    private func keepVoice(_ sample: VoiceSample) -> UUID {
        let store = voice
        voiceQueue.async {
            guard Settings.keepVoice else { return }
            guard let key = VoiceKey.get() else { return self.warnVoiceNotKept() }
            do {
                try store.save(sample, key: key)
                store.prune()
                Log.write(String(format: "voice: kept %.1f s of audio", Audio.seconds(sample.audio)))
            } catch {
                Log.write("voice: \(error.localizedDescription)")
                self.warnVoiceNotKept()
            }
            DispatchQueue.main.async { self.onChange() }
        }
        return sample.id
    }

    /// Says that the voice isn't being kept though the user asked for it, once each time the app runs.
    private func warnVoiceNotKept() {
        DispatchQueue.main.async {
            guard !self.warnedVoiceNotKept else { return }
            self.warnedVoiceNotKept = true
            self.notify(tr("No se ha podido guardar tu voz para entrenar", "Couldn't keep your voice for training"))
        }
    }

    /// The user has moved on from a kept dictation, having made these edits to it.
    private func reviewVoice(_ id: UUID, edits: EditDiff.Edits) {
        let store = voice
        voiceQueue.async {
            guard Settings.keepVoice, let key = VoiceKey.get() else { return }
            do {
                try store.review(id, fixes: edits.corrections, corrected: edits.corrected,
                                 doubtful: edits.unexplained, key: key)
                Log.write("voice: reviewed, \(edits.corrections.count) fix(es)"
                    + (edits.unexplained ? ", other changes: not for training" : ""))
            } catch {
                Log.write("voice: \(error.localizedDescription)")
            }
        }
    }

    /// Keeps dictations out of training: the user said not to learn what they fixed in them.
    private func excludeVoice(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let store = voice
        voiceQueue.async {
            guard let key = VoiceKey.get() else { return }
            do {
                try store.exclude(ids, key: key)
                Log.write("voice: \(ids.count) recording(s) left out of training")
            } catch {
                Log.write("voice: \(error.localizedDescription)")
            }
        }
    }

    /// Which dictations are still kept for training.
    func voiceIDs() -> Set<UUID> { voice.ids() }

    /// Dictations kept for training so far.
    func voiceUsage() -> VoiceStore.Usage { voice.usage() }

    /// Turning it off deletes what was kept, and the key.
    func voiceSettingChanged() {
        if !Settings.keepVoice {
            training.voiceDeleted()
            setTraining(false)
        }
        let store = voice, on = Settings.keepVoice
        voiceQueue.async {
            if on {
                store.prune()
            } else if FileManager.default.fileExists(atPath: store.folder.path) {
                store.deleteAll()
                VoiceKey.delete()
                Log.write("voice: deleted every kept dictation")
            }
            DispatchQueue.main.async { self.onChange() }
        }
    }

    func deleteVoice() {
        training.voiceDeleted()
        let store = voice
        voiceQueue.async {
            store.deleteAll()
            VoiceKey.delete()
            Log.write("voice: deleted every kept dictation")
            DispatchQueue.main.async { self.onChange() }
        }
    }

    // MARK: Learning the voice

    /// The engine loaded, if it can be taught.
    private var teachable: TeachableEngine? {
        switch engine {
        case is TranscribeCppEngine: return .cohere
        case let whisper as WhisperEngine: return TeachableEngine(modelFile: whisper.model.lastPathComponent)
        default: return nil
        }
    }

    private func makeTraining() -> NightTraining {
        NightTraining(voice: voice, engine: Settings.teachable, app: NightTraining.App(
            isBusy: { [weak self] in self?.isBusy != false },
            engine: { [weak self] in self?.isEnabled == true ? self?.teachable : nil },
            letGo: { [weak self] done in self?.lendMemory(done) },
            comeBack: { [weak self] in
                guard let self, self.isEnabled else { return }
                self.reloadEngine()
                self.reloadPreview()
            },
            forget: { [weak self] ids in
                guard let self else { return }
                let store = self.voice
                self.voiceQueue.async {
                    store.delete(ids)
                    Log.write("voice: deleted \(ids.count) dictation(s) the model has learned from")
                    DispatchQueue.main.async { self.onChange() }
                }
            },
            notes: { [weak self] in self?.learned.pairs ?? [] },
            vocabulary: { PersonalDictionary(contentsOf: Settings.dictionaryURLs).vocabulary },
            examined: { [weak self] engine, results in
                guard let self else { return }
                if let results { self.learned.examined(results, of: engine) } else { self.learned.unlearned(by: engine) }
                self.onChange()
            }))
    }

    /// Lets go of every model, then calls `done`. A dictation meanwhile is told that the engine
    /// is loading, and the training stops.
    private func lendMemory(_ done: @escaping () -> Void) {
        loadGeneration += 1
        engine = nil
        status = .loading
        previewEngine = nil
        previewModel = nil
        previewSlot.unload()
        nameListener.unload()
        engineSlot.unload()
        engineSlot.async(done)
    }

    /// The switch in Settings. It learns from the kept dictations, so it keeps them from now on.
    func setTraining(_ on: Bool) {
        guard on != Settings.trainAtNight else { return }
        Settings.trainAtNight = on
        Log.write("training: switched \(on ? "on" : "off")")
        guard on else { return training.stop() }
        if !Settings.keepVoice {
            UserDefaults.standard.set(true, forKey: Settings.Key.keepVoice)
            voiceSettingChanged()
        }
        training.start()
    }

    // MARK: Practice

    /// Starts reading sentences with a noted word. They are kept as dictations are, so it takes
    /// `Settings.trainAtNight`.
    func practise(_ pair: LearnedPair) -> PracticeSession? {
        endPractice()
        guard Settings.trainAtNight, let language = PracticeSession.language(for: training.engine) else { return nil }
        practice = PracticeSession(pair, language: language, app: PracticeSession.App(
            obstacle: { [weak self] in
                guard let self, self.isEnabled else { return tr("Musita está apagado", "Musita is off") }
                if let why = self.whyNotListening { return why }
                return self.isBusy ? tr("Termina antes el dictado, la reunión o la charla", "Finish the dictation, meeting or chat first") : nil
            },
            hear: { [weak self] samples, language, done in self?.hear(samples, language, done) },
            keep: { [weak self] sample, done in self?.keepPractice(sample, of: pair, done) }))
        return practice
    }

    func endPractice() {
        practice?.stop()
        practice = nil
    }

    private func hear(_ samples: [Float], _ language: String, _ done: @escaping (String?) -> Void) {
        guard let engine else { return done(nil) }
        engineSlot.async {
            let heard = try? engine.hear(samples, language: language, vocabulary: [], timings: false).text
            DispatchQueue.main.async {
                if heard == nil {
                    Log.write("practice: the engine couldn't hear it")
                    if engine is TranscribeCppEngine { self.reloadEngine() }
                }
                done(heard)
            }
        }
    }

    private func keepPractice(_ sample: VoiceSample, of pair: LearnedPair, _ done: @escaping (Bool) -> Void) {
        let store = voice
        voiceQueue.async {
            let saved = Settings.keepVoice && VoiceKey.get().map { key in (try? store.save(sample, key: key)) != nil } == true
            Log.write(saved ? String(format: "practice: kept %.1f s of audio", Audio.seconds(sample.audio)) : "practice: couldn't keep the recording")
            DispatchQueue.main.async {
                if saved { self.learned.practiced(id: pair.id, recording: sample.id) }
                done(saved)
                self.onChange()
            }
        }
    }

    // MARK: Style

    /// Asks the model for the dictation in `style` and, if what comes back passes
    /// `StyleCheck` and differs from the dictation, shows it on the pill for the user to pick;
    /// otherwise delivers the dictation as spoken. The rewrite is never pasted unseen. The model
    /// is given the words as they are spelt; the vowels in `drawnOut` are written into both.
    private func restyle(_ text: String, _ style: Style, drawnOut: [DrawnOut.Stretch], then deliver: @escaping Delivery) {
        let spoken = DrawnOut.apply(drawnOut, to: text)
        guard style != .asIs, !text.isEmpty, Restyler.isAvailable else { return deliver(spoken, false, true) }
        let started = Date()
        isResolving = true
        let offer = { [weak self] (rewrite: String) in self?.offer(rewrite, of: spoken, style: style, deliver: deliver) }
        Task {
            let answer = await Restyler.rewrite(text, style: style)
            DispatchQueue.main.async {
                self.isResolving = false
                let seconds = String(format: "%.2f s", Date().timeIntervalSince(started))
                // The user is already dictating again: the pill can't ask, and ⌘V would arrive
                // with the key held. It goes to the history.
                guard !self.isRecording else {
                    Log.write("style: another dictation started, not pasted")
                    return deliver(spoken, false, false)
                }
                guard let answer else {
                    Log.write("style: no answer in \(seconds), pasted as spoken")
                    return deliver(spoken, false, true)
                }
                let rewrite = StyleCheck.tidy(answer, original: text)
                let problems = StyleCheck.problems(original: text, rewrite: rewrite)
                // What was wrong is logged by kind only: the log never holds what was said.
                guard problems.isEmpty else {
                    Log.write("style: rewrite refused (\(problems.map(\.rawValue).joined(separator: ", "))) in \(seconds)")
                    return deliver(spoken, false, true)
                }
                guard !StyleCheck.isSame(text, rewrite) else {
                    Log.write("style: rewrite reads the same, in \(seconds)")
                    return deliver(spoken, false, true)
                }
                Log.write("style: \(style.rawValue) offered in \(seconds), \(text.count) → \(rewrite.count) characters")
                offer(DrawnOut.apply(drawnOut, to: rewrite))
            }
        }
    }

    private func offer(_ rewrite: String, of original: String, style: Style,
                       deliver: @escaping Delivery) {
        choiceID += 1
        let id = choiceID
        choice = PendingChoice(id: id, original: original, rewrite: rewrite, deliver: deliver)
        hotkeys.isChoosing = true
        hud.choose(rewrite, hint: tr("↩ \(style.title)  ·  esc Original  ·  otra tecla: no pegar",
                                     "↩ \(style.title)  ·  esc Original  ·  any other key: don't paste")) { [weak self] in
            self?.pick(.rewrite)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.choicePatience) { [weak self] in
            guard let self, self.choice?.id == id else { return }
            self.pick(.dismiss)
        }
    }

    /// Answers the pill's offer: paste one version, or neither (the dictation as spoken goes to
    /// the history, so ⌃⌘V still pastes it).
    private func pick(_ picked: HotkeyMonitor.Choice) {
        guard let pending = choice else { return }
        choice = nil
        hotkeys.isChoosing = false
        Log.write("style: picked \(picked)")
        switch picked {
        case .rewrite: pending.deliver(pending.rewrite, true, true)
        case .original: pending.deliver(pending.original, false, true)
        case .dismiss: pending.deliver(pending.original, false, false)
        }
    }

    // MARK: Learning

    /// Settles the names that sound like a different one written on screen, before the text is
    /// pasted. Only when the user asked for it (`Settings.matchNames`).
    private func resolve(_ text: String, then deliver: @escaping (String) -> Void) {
        guard Settings.learn, Settings.matchNames else { return deliver(text) }
        let context = ScreenContext.read()
        var questions: [(range: NSRange, question: WordChooser.Question)] = []
        for name in ScreenContext.names(in: text).flatMap({ $0.split(separator: " ").map(String.init) }) {
            guard let range = text.range(of: name), !context.shows(name) else { continue }
            let spot = NSRange(range, in: text)
            guard !questions.contains(where: { NSIntersectionRange($0.range, spot).length > 0 }),
                  let twin = context.names.flatMap({ $0.split(separator: " ").map(String.init) })
                      .first(where: { SoundAlike.similarity($0, name) >= 0.6 }) else { continue }
            questions.append((spot, WordChooser.Question(sentence: text.sentence(blanking: range), options: [name, twin])))
        }
        guard !questions.isEmpty else { return deliver(text) }

        // Last first, so replacing one leaves the ranges before it where they were.
        let asked = questions.sorted { $0.range.location > $1.range.location }.prefix(4)
        Task {
            let out = NSMutableString(string: text)
            var changed = 0
            for item in asked {
                let pick = await WordChooser.choose(item.question, context: context)
                guard pick > 0 else { continue }
                out.replaceCharacters(in: item.range, with: item.question.options[pick])
                changed += 1
            }
            let final = out as String
            DispatchQueue.main.async {
                Log.write("names: \(asked.count) in doubt, \(changed) changed")
                deliver(final)
            }
        }
    }

    /// Takes note of the words the engine didn't recognise when the user said them, to train it
    /// on their recordings. The text of later dictations isn't touched.
    private func learn(_ findings: [EditWatch.Finding]) {
        guard Settings.learn else { return }
        let before = learned.pairs
        var noted: [String] = [], recordings: [UUID] = [], unwanted: [UUID] = []
        for finding in findings {
            switch learned.record(finding.fix, recordings: finding.recordings, isWord: Speller.isWord,
                                  isOrdinary: Speller.isOrdinary, guesses: Speller.guesses) {
            case let .noted(pair):
                noted.append("\(pair.heard) → \(pair.meant)")
                recordings += finding.recordings
            case .ignored:
                unwanted += finding.recordings
            case .nothing:
                break
            }
        }
        excludeVoice(unwanted)
        Log.write("learning: \(findings.count) edit(s) seen, \(noted.count) noted, \(recordings.count) recording(s)")
        onChange()
        guard !noted.isEmpty else { return }
        // It is noted already; the user gets a few seconds to say no.
        let offer = { [weak self] in
            guard let self else { return }
            self.hud.offer(tr("Anotado para entrenar: ", "Noted for training: ") + noted.joined(separator: ", ")) { [weak self] in
                guard let self else { return }
                self.learned.restore(before)
                self.excludeVoice(recordings)
                Log.write("learning: taken back by the user")
                self.onChange()
            }
        }
        // Mid-dictation the pill is busy: say it when the dictation is over.
        if isRecording || isStarting { waitingOffer = offer } else { offer() }
    }

    /// The user may still be fixing by hand what was dictated last.
    var isWatchingEdits: Bool { watcher.isWatching }

    /// The app is about to close for an update: says so until it does.
    func sayUpdating() {
        hud.flash(tr("Actualizando Musita…", "Updating Musita…"), seconds: 60)
    }

    /// A notice that isn't about a dictation (the updater's). Mid-dictation the pill is busy,
    /// so it waits until the pill is free.
    func notify(_ text: String) {
        guard !isBusy else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.notify(text) }
            return
        }
        hud.flash(text, seconds: 4)
    }

    /// The pill goes back to rest, or says what it was waiting to say.
    private func rest() {
        if let offer = waitingOffer {
            waitingOffer = nil
            offer()
        } else {
            hud.showIdle()
        }
    }

    /// Stops learning a pronunciation, from its recordings too.
    func ignore(_ pair: LearnedPair) {
        if practice?.pair.id == pair.id { endPractice() }
        // As it is now: more may have been recorded since it was shown.
        let pair = learned.pairs.first { $0.id == pair.id } ?? pair
        learned.ignore(id: pair.id)
        excludeVoice(pair.recordings)
        onChange()
    }

    /// Tells the user where the text went when it wasn't simply pasted.
    private func report(_ outcome: Paster.Outcome) {
        switch outcome {
        case .pasted, .pastedAndKept:
            rest()
        case .copied(.noTextField):
            hud.flash(tr("No hay campo de texto: copiado, pega con ⌘V", "No text field — copied, paste with ⌘V"), seconds: 3)
        case .copied(.noPermission):
            hud.flash(tr("Copiado: pega con ⌘V", "Copied — paste with ⌘V"), seconds: 3)
        }
        Log.write("paste: \(outcome)")
    }

    private func play(_ chime: Chime) {
        guard Settings.sounds else { return }
        chime.play(volume: 0.35)
    }
}

/// The words of a recording under way, for the live preview: each piece sent to the main
/// engine (its final text once settled, the light model's guess until then) and the guess at
/// the stretch after them.
struct PreviewText {
    private var pieces: [String] = []
    var tail = ""

    /// The stretch was sent to the main engine as the next piece: the guess stands for it.
    mutating func cut() {
        pieces.append(tail)
        tail = ""
    }

    /// A piece with no guess of its own was sent: the call's audio.
    mutating func insert() { pieces.append("") }

    /// The main engine's text for piece `number` (counted from 1).
    mutating func settle(_ number: Int, _ text: String) {
        guard number >= 1, number <= pieces.count else { return }
        pieces[number - 1] = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var text: String { (pieces + [tail]).filter { !$0.isEmpty }.joined(separator: " ") }

    /// The last `count` words, for the line over the pill.
    static func lastWords(_ text: String, _ count: Int) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.suffix(count).joined(separator: " ")
    }
}
