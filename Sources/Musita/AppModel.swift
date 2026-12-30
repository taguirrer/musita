import AppKit
import ApplicationServices
import AVFoundation
import Combine
import DictationCore
import Engines
import ServiceManagement
import SwiftUI

/// What the window shows, and what it can ask for. It mirrors `DictationController` and the
/// system's permissions into published values, and owns the dictionary and snippet lists
/// while they are being edited.
final class AppModel: ObservableObject {
    enum MicrophoneAccess { case granted, denied, notAsked }

    let controller: DictationController
    let updater: Updater
    /// Reads the panel's text aloud.
    let speaker: Speaker
    /// Sample data for screenshots: nothing is read from or written to the user's files.
    let isPreview: Bool

    @Published private(set) var status = DictationController.Status.loading
    /// The window shows the first-run guide instead of its panes.
    @Published private(set) var showsWelcome = false
    @Published private(set) var isRecording = false
    /// A spoken conversation with Claude is on.
    @Published private(set) var isChatting = false
    /// The Claude app is on this Mac: without it there is no one to chat with.
    @Published private(set) var canChat = false
    @Published private(set) var history: [Dictation] = []
    @Published private(set) var stats = HistoryStore.Stats()
    @Published private(set) var microphone = MicrophoneAccess.notAsked
    /// The page of the guide on pasting is open by itself, from the window.
    @Published private(set) var showsPasteGuide = false
    /// Which other apps Musita may paste into. Optional: see `ControlAccess`.
    @Published private(set) var control = ControlAccess.none
    /// The window offers to paste by itself.
    @Published private(set) var offersPaste = false
    @Published private(set) var inputs: [AudioInput] = []
    /// The system's default input, which "System default" records from.
    @Published private(set) var defaultInput: AudioInput?
    /// How loud each microphone is, while Settings shows it. Not published here: only the
    /// meters redraw at its pace.
    let meters: InputMeters
    /// A Settings tab something outside the window asked to show; taken by the window.
    @Published var settingsRequest: SettingsView.Tab?
    /// The pane and Settings tab on show, to open the window there again after an update.
    var shownPane = Pane.home
    var shownTab = SettingsView.Tab.general
    /// Set to bring the window to the history; the window clears nothing, a new value is a new request.
    @Published var homeRequest: Date?
    /// Settings is showing the microphones; they are measured while the window is open too.
    var showsMeters = false { didSet { syncMeters() } }
    @Published private(set) var whisperModels: [String] = []
    @Published private(set) var cohereProblem: String?
    @Published private(set) var loginItem = false
    @Published private(set) var entries: [PersonalDictionary.Entry] = []
    @Published private(set) var snippets: [Snippet] = []
    /// Pronunciations noted from the user's edits, to train the engines on.
    @Published private(set) var learned: [LearnedPair] = []
    /// The dictations still kept, to tell which of those have a recording.
    @Published private(set) var recordings: Set<UUID> = []
    @Published private(set) var modelAvailable = false
    /// Dictations kept to train the engines on the user's voice.
    @Published private(set) var voice = VoiceStore.Usage()
    /// What the recent waits and this Mac say about the settings; nil until an engine is loaded.
    @Published private(set) var advice: PerformanceAdvisor.Advice?
    let machine = MachineProfile.current
    /// What was copied, newest first.
    @Published private(set) var clips: [ClipItem] = []
    /// The words of the recording under way, several times a second.
    @Published private(set) var liveText = ""
    @Published private(set) var isEnabled = true
    @Published private(set) var meetingStartedAt: Date?
    /// The panel's text: what is typed, pasted or dictated into it. Kept between launches.
    @Published var scratch = UserDefaults.standard.string(forKey: Settings.Key.scratch) ?? "" {
        didSet { if !isPreview { UserDefaults.standard.set(scratch, forKey: Settings.Key.scratch) } }
    }
    /// What was last cleared from the panel's text. In memory only: it goes with the app.
    @Published private(set) var clearedScratch: String?

    private var timer: Timer?
    /// The system answers these when it can: a microphone waking up, or a Mac short of memory,
    /// would freeze the window.
    private let systemReader = BackgroundReader("musita.system", read: SystemState.read)
    private let inputsReader = BackgroundReader("musita.inputs") {
        let inputs = AudioInputs.all()
        return (inputs: inputs, standard: AudioInputs.defaultInput(among: inputs))
    }
    private var downloadsWatch: AnyCancellable?
    private var trainingWatch: AnyCancellable?
    var training: NightTraining { controller.training }

    /// Model files being fetched. Their progress redraws whatever shows the model.
    var downloads: ModelDownloads { controller.downloads }

    /// The engine's own download, while the app can't dictate without it.
    var engineDownload: ModelDownloads.Job? {
        guard status == .downloading else { return nil }
        return downloads.jobs.values.max { $0.total < $1.total }
    }

    init(controller: DictationController, updater: Updater? = nil, speaker: Speaker? = nil, preview: Bool = false) {
        self.controller = controller
        self.updater = updater ?? Updater(controller: controller)
        self.speaker = speaker ?? Speaker()
        isPreview = preview
        meters = preview ? InputMeters(preview: ["builtin": 0.02, "usb": 0]) : InputMeters()
        refresh()
        if !preview {
            systemReader.onRead = { [weak self] in self?.apply($0) }
            inputsReader.onRead = { [weak self] in self?.apply(inputs: $0.inputs, standard: $0.standard) }
            // What to show first at launch depends on these two.
            apply(microphone: SystemState.microphoneAccess(), control: ControlAccess.current)
            refreshSystem()
            loadLists()
        }
        controller.onLiveText = { [weak self] text in
            guard let self, self.liveText != text else { return }
            self.liveText = text
        }
        controller.onMeetingText = { [weak self] text in self?.append(text, heading: tr("Reunión", "Meeting")) }
        downloadsWatch = controller.downloads.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        trainingWatch = controller.training.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    // MARK: The panel

    /// Empties the panel's text, which can be brought back until the next time.
    func clearScratch() {
        guard !scratch.isEmpty else { return }
        clearedScratch = scratch
        scratch = ""
    }

    func restoreScratch() {
        guard scratch.isEmpty, let text = clearedScratch else { return }
        scratch = text
        clearedScratch = nil
    }

    /// Adds text at the end of the panel's text, on a line of its own.
    func append(_ text: String, heading: String? = nil) {
        var block = text
        if let heading { block = "\(heading) · \(Date().formatted(date: .omitted, time: .shortened))\n\(text)" }
        if scratch.isEmpty { scratch = block } else { scratch += (scratch.hasSuffix("\n") ? "" : "\n") + block }
    }

    func toggleMeeting() {
        guard !isPreview else { return }
        controller.toggleMeeting()
        refresh()
    }

    func toggleChat() {
        guard !isPreview else { return }
        controller.toggleChat()
    }

    func setEnabled(_ on: Bool) {
        guard !isPreview else { return }
        controller.setEnabled(on)
        if !on { speaker.stop() }
        refresh()
    }

    func copy(_ clip: ClipItem) { if !isPreview { controller.clipboard.restore(clip) } }

    func remove(_ clip: ClipItem) {
        guard !isPreview else { return }
        controller.clipboard.store.remove(id: clip.id)
        refresh()
    }

    func imageURL(_ clip: ClipItem) -> URL? { controller.clipboard.store.imageURL(clip) }

    var needsSetup: Bool {
        if case .failed = status { return true }
        if status == .downloading || status == .noModel { return true }
        return microphone != .granted
    }

    // MARK: Keeping up to date

    /// Copies the controller's state. Called whenever it changes.
    func refresh() {
        if !isPreview {
            if status != controller.status { status = controller.status }
            if isRecording != controller.isRecording { isRecording = controller.isRecording }
            // The microphone would hear it.
            if controller.isRecording || controller.isChatting { speaker.stop() }
            if isChatting != controller.isChatting { isChatting = controller.isChatting }
        }
        if history != controller.history.items { history = controller.history.items }
        if clips != controller.clipboard.store.items { clips = controller.clipboard.store.items }
        if isEnabled != controller.isEnabled { isEnabled = controller.isEnabled }
        if meetingStartedAt != controller.meetingStartedAt { meetingStartedAt = controller.meetingStartedAt }
        let fresh = controller.history.stats()
        if stats != fresh { stats = fresh }
        guard !isPreview else { return }
        let kept = controller.voiceUsage()
        if voice != kept { voice = kept }
        refreshAdvice()
        let pairs = controller.learned.pairs.filter { $0.kind != .ignored }.map { $0.seen(with: training.engine) }
        if learned != pairs { learned = pairs }
        let ids = pairs.isEmpty ? [] : controller.voiceIDs()
        if recordings != ids { recordings = ids }
    }

    /// Permissions, microphones and models can change behind the app's back; while the window
    /// is open they are checked every so often.
    func startPolling() {
        guard !isPreview, timer == nil else { return }
        refreshSystem()
        loadLists()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.systemReader.poll()
            self?.inputsReader.poll()
        }
        syncMeters()
    }

    /// The microphone chosen in Settings changed (or was plugged in or out): the meters follow.
    func chosenInputChanged() {
        meters.chosenUID = (inputs.first { $0.uid == Settings.inputDeviceUID } ?? defaultInput)?.uid
    }

    private func syncMeters() {
        meters.isShown = showsMeters && timer != nil
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
        syncMeters()
    }

    /// Opens Settings on `tab` the next time the window shows (or now, if it is showing).
    /// Brings the window to the history.
    func openHome() {
        homeRequest = Date()
    }

    func openSettings(_ tab: SettingsView.Tab) {
        settingsRequest = tab
    }

    private func refreshSystem() {
        systemReader.refresh()
        inputsReader.refresh()
    }

    /// What the window shows of the system besides the microphones there are.
    private struct SystemState {
        var microphone: MicrophoneAccess
        var control: ControlAccess
        var whisperModels: [String]
        var cohereProblem: String?
        var modelAvailable: Bool
        var canChat: Bool
        var loginItem: Bool

        static func read() -> SystemState {
            var problem: String?
            if case let .failure(error) = EngineLocator.cohereModel() { problem = error.message }
            return SystemState(microphone: microphoneAccess(), control: ControlAccess.current,
                               whisperModels: EngineLocator.whisperModels().map(\.lastPathComponent), cohereProblem: problem,
                               modelAvailable: OnDeviceModel.isAvailable, canChat: ChatMode.isAvailable,
                               loginItem: AppModel.opensAtLogin)
        }

        static func microphoneAccess() -> MicrophoneAccess {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        }
    }

    private func apply(microphone access: MicrophoneAccess, control allowed: ControlAccess) {
        if microphone != access { microphone = access }
        if control != allowed { control = allowed }
        if allowed == .allApps, !Settings.hadControl { Settings.hadControl = true }
        let offer = allowed == .none && !Settings.pasteOfferDismissed
        if offersPaste != offer { offersPaste = offer }
        meters.isAllowed = access == .granted
    }

    private func apply(_ state: SystemState) {
        apply(microphone: state.microphone, control: state.control)
        if whisperModels != state.whisperModels { whisperModels = state.whisperModels }
        if cohereProblem != state.cohereProblem { cohereProblem = state.cohereProblem }
        if modelAvailable != state.modelAvailable { modelAvailable = state.modelAvailable }
        if canChat != state.canChat { canChat = state.canChat }
        if loginItem != state.loginItem { loginItem = state.loginItem }
        refreshAdvice()
    }

    private func apply(inputs devices: [AudioInput], standard: AudioInput?) {
        if inputs != devices { inputs = devices }
        if defaultInput != standard { defaultInput = standard }
        // Which one is chosen first: it decides which are measured.
        chosenInputChanged()
        meters.inputs = devices
    }

    // MARK: First run

    /// Shows the guide to someone new: nothing dictated yet. Also if nothing is missing, as when
    /// the app is installed again and macOS remembers its permissions: it is where the settings
    /// for this Mac are chosen.
    func welcomeIfNew() {
        guard !isPreview, !Settings.welcomeDone else { return }
        if history.isEmpty {
            Settings.startAsNew(on: machine)
            showsWelcome = true
        } else {
            Settings.welcomeDone = true
        }
    }

    /// What this Mac has room for, for the guide. Measured when first asked, before the guide's
    /// own downloads and models take their share.
    lazy var spare = isPreview ? SpareRoom(memoryGB: 7, diskBytes: 389_000_000_000) : SpareRoom.current(at: EngineLocator.supportFolder)

    /// The extras worth offering with `choice` as the engine, for they do something with it and fit.
    func extras(with choice: EngineChoice) -> [StartingExtra] {
        StartingExtra.allCases.filter { extra in
            switch extra {
            case .checkNames: return choice != .whisper  // it has nobody else to ask
            case .tellSpeakers: return true
            case .learnVoice: return choice != .apple && (isPreview || NightTraining.isPossible) && extra.fits(machine, spare)
            }
        }
    }

    /// Whether the feature is on, or will be once its model arrives.
    func isOnOrComing(_ extra: StartingExtra) -> Bool {
        if Settings.comingExtras.contains(extra) { return true }
        switch extra {
        case .checkNames: return Settings.checkNames
        case .tellSpeakers: return Settings.tellSpeakers
        case .learnVoice: return Settings.trainAtNight
        }
    }

    /// Leaves things as the guide's page of settings says.
    /// - Parameter offered: the extras it showed; the others aren't touched.
    func settle(opensAtLogin: Bool, extras chosen: Set<StartingExtra>, of offered: [StartingExtra]) {
        guard !isPreview else { return }
        settleLogin(opensAtLogin)
        for extra in offered where chosen.contains(extra) != isOnOrComing(extra) { set(extra, chosen.contains(extra)) }
    }

    /// Asks for the extras that were on their way when the app closed.
    func resumeExtras() {
        guard !isPreview else { return }
        let coming = Settings.comingExtras
        Settings.comingExtras = []
        // Without a part of the file there was no room for it, or it was cancelled.
        for extra in coming where downloads.wasInterrupted(models(for: extra)) { set(extra, true) }
    }

    private func models(for extra: StartingExtra) -> [DownloadableModel] {
        switch extra {
        case .checkNames: return [ModelCatalog.turbo]
        case .tellSpeakers: return [ModelCatalog.speakers]
        case .learnVoice: return []  // `NightTraining` sees to its own
        }
    }

    private func set(_ extra: StartingExtra, _ on: Bool) {
        if !on { cancelDownload(models(for: extra)) }
        switch extra {
        case .checkNames: setCheckNames(on)
        case .tellSpeakers: setTellSpeakers(on)
        case .learnVoice: return setTraining(on)
        }
        if on, !isOnOrComing(extra) { Settings.comingExtras.insert(extra) }
    }

    /// As macOS has it now; `loginItem` is what was last read of it.
    static var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    private func settleLogin(_ on: Bool) {
        Settings.loginSettled = true
        guard on != Self.opensAtLogin else { return }
        setLoginItem(on, saysWhy: false)
    }

    /// - Parameter sawPaste: the guide got as far as explaining the permission to paste, so the
    ///   window doesn't have to offer it.
    func finishWelcome(sawPaste: Bool = false) {
        guard !isPreview else { return }
        Settings.welcomeDone = true
        if sawPaste { declinePaste() }
        // Left before the page that asks.
        if !Settings.loginSettled { settleLogin(true) }
        // Everything was new to them: the next update's news are the first they should see.
        Settings.newsSeen.formUnion(NewsCatalog.all.map(\.id))
        showsWelcome = false
    }

    /// Switches to `choice` right away and fetches its model if it isn't here.
    func start(with choice: EngineChoice) {
        guard !isPreview else { return }
        Settings.engine = choice
        controller.reloadEngine(fetching: true)
    }

    // MARK: Models

    /// Fetches what `choice` needs and only then switches to it.
    func choose(engine choice: EngineChoice) {
        guard !isPreview else { return }
        switch status {
        case .noModel, .failed, .downloading: return start(with: choice)  // nothing working to keep meanwhile
        case .ready, .loading: break
        }
        let feature = choice == .whisper ? "Whisper" : tr("El motor", "The engine")
        controller.enable(feature, needs: ModelCatalog.missing(for: choice, language: Settings.language)) {
            Settings.engine = choice
            self.controller.reloadEngine()
        }
    }

    /// Fetches a Whisper model if it isn't here, then makes it the one Whisper uses.
    func choose(whisperModel file: String) {
        guard !isPreview else { return }
        let model = ModelCatalog.model(file: file)
        controller.enable("Whisper \(model?.title ?? file)", needs: model.map { [$0] } ?? []) {
            UserDefaults.standard.set(file, forKey: Settings.Key.whisperModel)
            self.controller.reloadEngine()
        }
    }

    /// Live words, once their light model is here.
    func setLivePreview(_ on: Bool) {
        guard !isPreview else { return }
        let turnOn = {
            UserDefaults.standard.set(on, forKey: Settings.Key.livePreview)
            self.controller.settingsChanged()
        }
        guard on, EngineLocator.previewModel() == nil else { return turnOn() }
        controller.enable(tr("Palabras en vivo", "Live words"), needs: [ModelCatalog.preview], turnOn: turnOn)
    }

    /// Telling apart the people in a meeting, from the next one on, once the model is here.
    func setTellSpeakers(_ on: Bool) {
        guard !isPreview else { return }
        controller.enable(tr("Distinguir a las personas", "Tell people apart"), needs: on ? [ModelCatalog.speakers] : []) {
            UserDefaults.standard.set(on, forKey: Settings.Key.tellSpeakers)
            Settings.comingExtras.remove(.tellSpeakers)
            self.controller.settingsChanged()
        }
    }

    /// Checking names with Whisper, once its model is here.
    func setCheckNames(_ on: Bool) {
        guard !isPreview else { return }
        let turnOn = {
            UserDefaults.standard.set(on, forKey: Settings.Key.checkNames)
            Settings.comingExtras.remove(.checkNames)
            self.controller.settingsChanged()
        }
        guard on, EngineLocator.namesModel() == nil else { return turnOn() }
        controller.enable(tr("Revisar nombres", "Check names"), needs: [ModelCatalog.turbo, ModelCatalog.vad], turnOn: turnOn)
    }

    func cancelDownload(_ models: [DownloadableModel]) {
        for extra in Settings.comingExtras where !Set(self.models(for: extra)).isDisjoint(with: models) { Settings.comingExtras.remove(extra) }
        downloads.cancel(models)
    }

    // MARK: Performance

    /// Weighs the recent waits against the settings as they are now. Cheap: called whenever the
    /// controller or a setting changes.
    func refreshAdvice() {
        guard !isPreview else { return }
        guard case let .ready(engine) = status else {
            if advice != nil { advice = nil }
            return
        }
        let setup = Settings.performanceSetup(engine: engine, cohereInstalled: cohereProblem == nil,
                                              whisperModels: whisperModels, languageModelAvailable: modelAvailable)
        var fresh = PerformanceAdvisor.advise(setup, summary: controller.performance.summary(engine: engine), machine: machine)
        let settled = Settings.settledSuggestions
        fresh.suggestions.removeAll { settled.contains($0.id) }
        if advice != fresh { advice = fresh }
    }

    /// Not to be suggested again: turned down, or taken.
    func settle(_ suggestion: PerformanceAdvisor.Suggestion) {
        Settings.settledSuggestions.insert(suggestion.id)
        refreshAdvice()
    }

    // MARK: Permissions

    func requestMicrophone() {
        if microphone == .notAsked {
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refreshSystem() } }
        } else {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        }
    }

    func requestControl() {
        if !isPreview { ControlAccess.request() }
    }

    func openPasteGuide() { showsPasteGuide = true }
    func closePasteGuide() { showsPasteGuide = false }

    /// The user would rather paste by hand.
    func declinePaste() {
        guard !isPreview else { return }
        Settings.pasteOfferDismissed = true
        offersPaste = false
    }

    /// Whether Musita used to paste by itself and macOS no longer lets it, as when a build is
    /// signed anew. True once; the window then offers it again.
    func lostControl() -> Bool {
        guard Settings.hadControl, ControlAccess.current == .none else { return false }
        Settings.hadControl = false
        Settings.pasteOfferDismissed = false
        return true
    }

    private func open(_ url: String) {
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }

    func setLoginItem(_ enabled: Bool) { setLoginItem(enabled, saysWhy: true) }

    /// - Parameter saysWhy: tell the user if macOS refuses; not when it was the guide's idea.
    private func setLoginItem(_ enabled: Bool, saysWhy: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.error("login item: \(error)")
            if saysWhy { NSAlert(error: error).runModal() }
        }
        // Now, or the switch would jump back until the system is read again.
        loginItem = AppModel.opensAtLogin
        refreshSystem()
    }

    // MARK: History

    func copy(_ dictation: Dictation) { Paster.copy(dictation.text) }

    func remove(_ dictation: Dictation) {
        controller.removeFromHistory(dictation.id)
        refresh()
    }

    func clearHistory() {
        controller.clearHistory()
        controller.clipboard.store.clear()
        refresh()
    }

    func deleteVoice() { controller.deleteVoice() }

    func setTraining(_ on: Bool) { if !isPreview { controller.setTraining(on) } }

    /// What keeping the history for less time would delete.
    func losses(changingTo retention: HistoryStore.Retention) -> (dictations: Int, copies: Int) {
        (controller.history.losses(changingTo: retention), controller.clipboard.store.losses(changingTo: retention))
    }

    // MARK: Dictionary and snippets

    /// Reads both lists from disk, unless they already match (so typing isn't interrupted).
    func loadLists() {
        guard !isPreview else { return }
        let loaded = PersonalDictionary(contentsOf: [Settings.dictionaryURL])
        if loaded.markdown != PersonalDictionary(entries: entries).markdown { entries = loaded.entries }
        let saved = Snippets.load(Settings.snippetsURL)
        if saved != snippets.filter({ !$0.trigger.isEmpty || !$0.expansion.isEmpty }) { snippets = saved }
    }

    /// A blank entry at the end, or the one already there; its id, to put the cursor in it.
    func addEntry() -> UUID {
        if let blank = entries.last, blank.term.isEmpty, blank.misheard.isEmpty { return blank.id }
        let entry = PersonalDictionary.Entry()
        entries.append(entry)
        return entry.id
    }

    /// Adds an entry as it is. False if it couldn't be saved.
    func add(_ entry: PersonalDictionary.Entry) -> Bool {
        loadLists()
        entries.append(entry)
        return saveDictionary()
    }

    func removeEntry(_ id: UUID) {
        let term = entries.first { $0.id == id }?.term
        entries.removeAll { $0.id == id }
        saveDictionary()
        let url = Settings.dictionaryURL
        if !isPreview, let term { Backups(beside: url).forget(term: term, in: url.lastPathComponent) }
    }

    /// A text field's window onto one field of an entry; every edit is saved.
    func binding(entry id: UUID, _ field: WritableKeyPath<PersonalDictionary.Entry, String>) -> Binding<String> {
        Binding(get: { self.entries.first { $0.id == id }?[keyPath: field] ?? "" },
                set: { value in
                    guard let index = self.entries.firstIndex(where: { $0.id == id }) else { return }
                    self.entries[index][keyPath: field] = value
                    self.saveDictionary()
                })
    }

    @discardableResult private func saveDictionary() -> Bool {
        guard !isPreview else { return true }
        do {
            try PersonalDictionary(entries: entries).save(to: Settings.dictionaryURL)
            return true
        } catch {
            Log.error("dictionary: \(error.localizedDescription)")
            return false
        }
    }

    /// The word whose row is open to read sentences with it, and the sentences; without them,
    /// learning the voice is off.
    @Published private(set) var practising: UUID?
    @Published private(set) var practice: PracticeSession?

    /// Whether there is anything to gain by reading aloud: a Mac that can train, and a language it trains in.
    var canPractise: Bool { isPreview || (NightTraining.isPossible && PracticeSession.language(for: training.engine) != nil) }

    func practise(_ pair: LearnedPair) {
        guard !isPreview else { return }
        practice = controller.practise(pair)
        practising = pair.id
    }

    func endPractice() {
        guard !isPreview else { return }
        controller.endPractice()
        practice = nil
        practising = nil
    }

    /// Never note it again, and keep its recordings out of training.
    func ignore(_ pair: LearnedPair) {
        guard !isPreview else { return }
        if practising == pair.id { endPractice() }
        controller.ignore(pair)
    }

    /// A blank snippet at the end, or the one already there; its id, to put the cursor in it.
    func addSnippet() -> UUID {
        if let blank = snippets.last, blank.trigger.isEmpty, blank.expansion.isEmpty { return blank.id }
        let snippet = Snippet()
        snippets.append(snippet)
        return snippet.id
    }

    /// Has `trigger` write `expansion`, in place of what it wrote. False if it couldn't be saved.
    func setSnippet(_ trigger: String, _ expansion: String) -> Bool {
        loadLists()
        if let index = snippets.firstIndex(where: { $0.trigger.localizedCaseInsensitiveCompare(trigger) == .orderedSame }) {
            snippets[index].expansion = expansion
        } else {
            snippets.append(Snippet(trigger: trigger, expansion: expansion))
        }
        return saveSnippets()
    }

    func removeSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        saveSnippets()
        let url = Settings.snippetsURL
        if !isPreview { Backups(beside: url).forget(id: id, in: url.lastPathComponent) }
    }

    func binding(snippet id: UUID, _ field: WritableKeyPath<Snippet, String>) -> Binding<String> {
        Binding(get: { self.snippets.first { $0.id == id }?[keyPath: field] ?? "" },
                set: { value in
                    guard let index = self.snippets.firstIndex(where: { $0.id == id }) else { return }
                    self.snippets[index][keyPath: field] = value
                    self.saveSnippets()
                })
    }

    @discardableResult private func saveSnippets() -> Bool {
        guard !isPreview else { return true }
        do {
            try Snippets.save(snippets.filter { !$0.trigger.isEmpty || !$0.expansion.isEmpty }, to: Settings.snippetsURL)
            return true
        } catch {
            Log.error("snippets: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Sample data

    /// A model filled with made-up dictations, for rendering the window without the user's data.
    /// - Parameter setUp: false shows the window as it is before permissions are granted.
    /// - Parameter downloading: shows the engine's model, or live words' (`ModelCatalog.preview`), on its way.
    /// - Parameter practising: shows a word's sentences in this step; `.ready("off")`, as they are with learning the voice off.
    static func preview(setUp: Bool = true, control: ControlAccess = .allApps, meeting: Bool = false, practising: PracticeSession.Step? = nil, downloading: DownloadableModel? = nil, voice: Speaker.State = .idle) -> AppModel {
        let store = HistoryStore(url: nil)
        let now = Date()
        let samples: [(Double, String, Double, String)] = [
            (-26 * 3600, tr("Gracias por la actualización. Vamos con la segunda opción y repasamos los números el viernes.",
                 "Thanks for the update. Let's go with the second option and look over the numbers on Friday."), 7.4, "Mail"),
            (-25 * 3600, tr("Añade una nota al ticket: el cliente confirma la entrega el jueves por la mañana.",
                 "Add a note to the ticket: the customer confirms delivery on Thursday morning."), 6.8, "Safari"),
            (-3 * 3600, tr("Buenos días a todos. Os paso el resumen de la reunión de ayer y los siguientes pasos.",
                 "Good morning, everyone. Here's the summary of yesterday's meeting and the next steps."), 6.1, "Slack"),
            (-2 * 3600, tr("Revisa la integración con Chargebee: las facturas de noviembre no se están sincronizando con HubSpot.",
                 "Check the Chargebee integration: November's invoices aren't syncing with HubSpot."), 7.9, "Xcode"),
            (-12 * 60, tr("Perfecto, lo reviso esta tarde y te digo algo antes de las seis.",
                 "Perfect, I'll go over it this afternoon and get back to you before six."), 4.2, "Messages"),
        ]
        for (offset, text, seconds, app) in samples {
            store.add(Dictation(date: now.addingTimeInterval(offset), text: text, audioSeconds: seconds,
                                engine: "Cohere Transcribe", app: app))
        }
        let clips = ClipboardStore(url: nil, folder: nil)
        for (offset, kind, text, app) in [
            (-25.5 * 3600, ClipItem.Kind.text, "https://github.com/taguirrer/musita/pulls", "Safari"),
            (-2.5 * 3600, .files, tr("/Users/nombre/Documents/Factura-noviembre.pdf\n/Users/nombre/Documents/Albarán.pdf",
                                            "/Users/name/Documents/Invoice-november.pdf\n/Users/name/Documents/Delivery-note.pdf"), "Finder"),
            (-50 * 60, .image, "", "Shottr"),
            (-5 * 60, .text, tr("nombre@ejemplo.com", "name@example.com"), "Mail"),
        ] as [(Double, ClipItem.Kind, String, String)] {
            clips.add(ClipItem(date: now.addingTimeInterval(offset), kind: kind, text: text,
                               pixelWidth: kind == .image ? 1280 : nil, pixelHeight: kind == .image ? 800 : nil, app: app))
        }
        let model = AppModel(controller: DictationController(history: store, clipboard: clips), speaker: Speaker(preview: voice), preview: true)
        model.clips = clips.items
        model.scratch = tr("Ideas para la demo del viernes:\n- enseñar el historial del portapapeles\n- dictar directamente aquí con el ⌘ derecho",
                           "Ideas for Friday's demo:\n- show the clipboard history\n- dictate right here with the right ⌘")
        if meeting {
            model.meetingStartedAt = now.addingTimeInterval(-(23 * 60 + 41))
            model.liveText = tr("vale entonces quedamos en que la entrega es el jueves y Marta revisa los números",
                                "okay so we agree that delivery is on Thursday and Marta goes over the numbers")
        }
        model.status = .ready(engine: "Cohere Transcribe")
        if let downloading {
            model.downloads.pretend(downloading, fraction: 0.37)
            if downloading != ModelCatalog.preview { model.status = .downloading }
        } else if !setUp {
            model.status = .noModel
        }
        model.microphone = setUp ? .granted : .notAsked
        model.control = setUp ? control : .none
        model.offersPaste = setUp && control == .none
        model.inputs = [AudioInput(uid: "builtin", name: "Micrófono del MacBook Pro"), AudioInput(uid: "usb", name: "Interfaz de audio USB"),
                        AudioInput(uid: "headset", name: "Auriculares Bluetooth", isBluetooth: true)]
        model.defaultInput = model.inputs[0]
        model.whisperModels = ["ggml-large-v3-turbo.bin", "ggml-large-v3.bin"]
        model.entries = [
            .init(term: "Chargebee", misheard: "ChargeB; Charge B", note: tr("facturación", "billing")),
            .init(term: "HubSpot", misheard: "Javespot"),
            .init(term: "Kubernetes"),
            .init(term: "Musita"),
        ]
        var recorded = LearnedPair(heard: "Matías", meant: "Mathieu", heardIsReal: true)
        recorded.recordings = [UUID(), UUID(), UUID()]
        var hubSpot = LearnedPair(heard: "Javespot", meant: "HubSpot")
        hubSpot.result = Exam.Tally(said: 2, found: 2)
        var chargebee = LearnedPair(heard: "charge bee", meant: "Chargebee")
        chargebee.result = Exam.Tally(said: 3, found: 1)
        model.learned = [recorded, chargebee, hubSpot]
        if let practising {
            model.practising = recorded.id
            if practising != .ready("off") {
                let session = PracticeSession(recorded, language: tr("es", "en"),
                                              app: PracticeSession.App(obstacle: { nil }, hear: { _, _, _ in }, keep: { _, _ in }))
                session.pretend(practising, index: practising == .done ? Practice.count : 1)
                model.practice = session
            }
        }
        model.recordings = Set(recorded.recordings)
        model.modelAvailable = true
        model.canChat = true
        var nights = TrainingLog()
        nights.add(TrainingLog.Night(date: now.addingTimeInterval(-9 * 3600), dictations: 61, minutes: 34,
                                     before: Exam.Score(words: 912, errors: 41), after: Exam.Score(words: 912, errors: 26), accepted: true))
        model.training.pretend(.waiting(.voice(12, of: 30)), nights)
        let waits = (0..<12).map { LatencySample(engine: "Cohere Transcribe", audioSeconds: 6, waitSeconds: 0.25 + Double($0 % 4) * 0.05) }
        model.advice = PerformanceAdvisor.advise(
            PerformanceAdvisor.Setup(engine: "Cohere Transcribe", cohereInstalled: true, whisperModels: model.whisperModels,
                                     whisperModel: nil, language: "es", learn: true, matchNames: false, languageModelAvailable: true),
            summary: LatencySummary(waits), machine: model.machine)
        model.snippets = [
            Snippet(trigger: "mi email", expansion: "nombre@ejemplo.com"),
            Snippet(trigger: "firma", expansion: "Un saludo,\nNombre Apellido"),
        ]
        return model
    }
}
