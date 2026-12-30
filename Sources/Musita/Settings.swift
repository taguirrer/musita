import DictationCore
import Engines
import Foundation

/// Preferences, kept in the app's defaults. The settings window writes the same keys through
/// `@AppStorage`, so the names in `Key` are the single source for both.
enum Settings {
    enum Key {
        static let engine = "engine"
        static let whisperModel = "whisperModel"
        static let language = "language"
        static let hotkey = "hotkey"
        static let cleanUp = "cleanUp"
        static let takeBack = "takeBackCorrections"
        static let sounds = "sounds"
        /// Named for what it did first, so whoever had it on keeps it.
        static let lowerVolume = "pauseMusicWhileDictating"
        static let history = "historyRetention"
        static let inputDevice = "inputDeviceUID"
        static let learn = "learnFromEdits"
        static let matchNames = "matchNamesOnScreen"
        static let checkNames = "checkNamesWithWhisper"
        static let keepVoice = "keepVoiceForTraining"
        static let trainAtNight = "trainAtNight"
        static let autoUpdate = "autoUpdate"
        static let updateBranch = "updateBranch"
        /// Performance suggestions the user turned down or already took.
        static let settledSuggestions = "settledPerformanceSuggestions"
        static let livePreview = "livePreview"
        static let tellSpeakers = "tellSpeakersApart"
        static let clipboardHistory = "clipboardHistory"
        static let enabled = "enabled"
        static let scratch = "panelScratch"
        static let style = "style"
        static let drawnOut = "writeDrawnOutVowels"
        static let appRules = "appRules"
        static let callAudio = "meetingCallAudio"
        static let offerCalls = "offerToRecordCalls"
        static let chatReading = "chatReading"
        static let chatWaits = "chatWaitsForWord"
        static let chatSending = "chatSending"
        static let ownVoice = "readWithOwnVoice"
    }

    private static let defaults = UserDefaults.standard

    /// How the app starts on a Mac where it is new: more than what a missing setting means, which
    /// stays as it was so that nothing changes for whoever has the app already. What takes a
    /// download or memory isn't here: the guide offers it (`StartingExtra`).
    static func startAsNew(on machine: MachineProfile) {
        var start = [Key.lowerVolume, Key.drawnOut, Key.chatWaits]
        // It reads the window on every dictation: not where that would be felt.
        if machine.tier > .light { start.append(Key.matchNames) }
        for key in start where defaults.object(forKey: key) == nil { defaults.set(true, forKey: key) }
    }

    /// Extras chosen in the guide whose model hasn't arrived yet, to go on if the app closes.
    static var comingExtras: Set<StartingExtra> {
        get { Set((defaults.stringArray(forKey: "comingExtras") ?? []).compactMap(StartingExtra.init)) }
        set { defaults.set(newValue.isEmpty ? nil : newValue.map(\.rawValue).sorted(), forKey: "comingExtras") }
    }

    /// Whether the guide has settled if the app opens at login: on, unless the user said no.
    static var loginSettled: Bool {
        get { defaults.bool(forKey: "loginSettled") }
        set { defaults.set(newValue, forKey: "loginSettled") }
    }

    /// Shown in the Language picker; "" detects the language. Cohere Transcribe has no Catalan.
    static var languages: [(code: String, title: String)] { [
        ("", tr("Automático", "Detect automatically")), ("es", tr("Español", "Spanish")), ("en", tr("Inglés", "English")), ("ca", tr("Catalán (solo Whisper)", "Catalan (Whisper only)")),
        ("fr", tr("Francés", "French")), ("de", tr("Alemán", "German")), ("it", tr("Italiano", "Italian")), ("pt", tr("Portugués", "Portuguese")),
    ] }

    private static func string(_ key: String) -> String? {
        guard let value = defaults.string(forKey: key), !value.isEmpty else { return nil }
        return value
    }

    static var engine: EngineChoice {
        get { EngineChoice(rawValue: string(Key.engine) ?? "") ?? .automatic }
        set { defaults.set(newValue.rawValue, forKey: Key.engine) }
    }

    /// What the chosen engine still needs before it can dictate.
    static var missingModels: [DownloadableModel] { ModelCatalog.missing(for: engine, language: language) }

    /// File name of the chosen Whisper model; nil uses the default one.
    static var whisperModel: String? { string(Key.whisperModel) }

    /// nil detects the language of each dictation.
    static var language: String? { string(Key.language) }

    /// Any key, picked by pressing it. Right Command by default: Fn is the key other dictation
    /// apps and macOS itself listen to, and Right Option types symbols (@, #, brackets) on many
    /// keyboard layouts.
    static var hotkey: Hotkey {
        get { Hotkey(rawValue: string(Key.hotkey) ?? "") ?? .rightCommand }
        set { defaults.set(newValue.rawValue, forKey: Key.hotkey) }
    }

    /// Remove filler sounds and obey "new line" / "nueva línea".
    static var cleanUp: Bool { defaults.object(forKey: Key.cleanUp) as? Bool ?? true }

    /// Leave out what the speaker takes back: "a las cinco, no, a las seis". Not in meetings.
    static var takeBack: Bool { defaults.object(forKey: Key.takeBack) as? Bool ?? true }

    /// A short sound when listening starts and when it ends.
    static var sounds: Bool { defaults.object(forKey: Key.sounds) as? Bool ?? true }

    /// What a meeting records besides the microphone.
    static var callAudio: CallRecorder.Source { CallRecorder.Source(rawValue: string(Key.callAudio) ?? "") ?? .call }

    /// Record a meeting when a call starts, unless the user cancels, and end it with the call.
    static var offerCalls: Bool { defaults.object(forKey: Key.offerCalls) as? Bool ?? true }

    /// What chat mode reads of each answer.
    static var chatReading: ChatReading { ChatReading(rawValue: string(Key.chatReading) ?? "") ?? .gist }

    /// What sends a message in chat mode.
    static var chatSending: ChatSending { ChatSending(rawValue: string(Key.chatSending) ?? "") ?? .word }

    /// After an answer, chat mode writes nothing until it is told "escribe".
    static var chatWaits: Bool { defaults.bool(forKey: Key.chatWaits) }

    /// Read texts in Spanish with the voice made from the user's, if there is one: see `OwnVoiceReader`.
    /// Off unless asked for: it takes 3.5 GB while it reads.
    static var ownVoice: Bool { defaults.bool(forKey: Key.ownVoice) }

    /// Turn the Mac's volume down while recording, and back up after: see `VolumeDucker`.
    static var lowerVolume: Bool { defaults.bool(forKey: Key.lowerVolume) }

    static var historyRetention: HistoryStore.Retention {
        HistoryStore.Retention(rawValue: string(Key.history) ?? "") ?? .forever
    }

    /// UID of the microphone to record from; nil follows the system's default input.
    static var inputDeviceUID: String? { string(Key.inputDevice) }

    /// Watch the field after a paste and learn the words the user fixes by hand.
    static var learn: Bool { defaults.object(forKey: Key.learn) as? Bool ?? true }

    /// Spell names as they are written around the field dictated into (`ScreenNames`). Off unless
    /// asked for: it reads the window, and can change a name that was heard right.
    static var matchNames: Bool { defaults.bool(forKey: Key.matchNames) }

    /// Ask Whisper about the words that may be a misheard name, when the engine is Cohere
    /// Transcribe (`NameCheck`). Off unless asked for: it takes 2 GB, and it has been measured
    /// on recordings only, not yet in daily use.
    static var checkNames: Bool { defaults.bool(forKey: Key.checkNames) }

    /// How dictations are written in the apps without a rule of their own. With a style other
    /// than `asIs`, each is offered rewritten before it is pasted.
    private static var usualWriting: Writing {
        Writing(style: Style(rawValue: string(Key.style) ?? "") ?? .asIs, drawnOut: defaults.bool(forKey: Key.drawnOut))
    }

    private static var appRules: AppRules { AppRules(json: string(Key.appRules) ?? "") }

    /// How dictations are written in the app with this bundle identifier.
    static func writing(in app: String?) -> Writing { appRules.writing(in: app, otherwise: usualWriting) }

    /// Whether drawn-out vowels are written as they sound in some app. Which app a dictation
    /// ends up in is only known when it is pasted, so they are listened for in all.
    static var listensForDrawnOut: Bool { usualWriting.drawnOut || appRules.rules.contains { $0.writing.drawnOut } }

    /// Keep each dictation's audio, encrypted, to train the engines on the user's voice. Off
    /// unless asked for.
    static var keepVoice: Bool { defaults.bool(forKey: Key.keepVoice) }

    /// Whether the user has ever set `keepVoice`, either way.
    static var keepVoiceWasChosen: Bool { defaults.object(forKey: Key.keepVoice) != nil }

    /// The chosen engine, if it is one that can be taught the user's voice.
    static var teachable: TeachableEngine? {
        engine.original(whisperModel: whisperModel).flatMap { TeachableEngine(modelFile: $0.lastPathComponent) }
    }

    /// Teach the chosen engine the user's voice while the Mac is idle (`NightTraining`). Off unless
    /// asked for; it needs `keepVoice`.
    static var trainAtNight: Bool {
        get { defaults.bool(forKey: Key.trainAtNight) }
        set { defaults.set(newValue, forKey: Key.trainAtNight) }
    }

    static let voiceFolder = EngineLocator.supportFolder.appendingPathComponent("Voice")

    /// Get new versions without being asked: downloaded, or built from the source checkout when
    /// the followed branch has new commits.
    static var autoUpdate: Bool { defaults.object(forKey: Key.autoUpdate) as? Bool ?? true }

    /// The branch of origin the updater follows.
    static var updateBranch: String { string(Key.updateBranch) ?? UpdatePolicy.defaultBranch }

    /// When the updater last looked for new commits.
    static var lastUpdateCheck: Date? {
        get { defaults.object(forKey: "lastUpdateCheck") as? Date }
        set { defaults.set(newValue, forKey: "lastUpdateCheck") }
    }

    /// The last commit whose build failed; automatic checks don't try it again.
    static var failedUpdate: String? {
        get { string("failedUpdate") }
        set { defaults.set(newValue, forKey: "failedUpdate") }
    }

    /// The commit that ran last, to tell when a new version runs for the first time.
    static var lastRunCommit: String? {
        get { string("lastRunCommit") }
        set { defaults.set(newValue, forKey: "lastRunCommit") }
    }

    /// The commit the updater was installing when the app closed, to say so once it is back.
    static var installingUpdate: String? {
        get { string("installingUpdate") }
        set { defaults.set(newValue, forKey: "installingUpdate") }
    }

    /// The window's pane ("home", "settings.general"…) when an update closed the app with it
    /// open, to open it again there.
    static var reopenAfterUpdate: String? {
        get { string("reopenAfterUpdate") }
        set { defaults.set(newValue, forKey: "reopenAfterUpdate") }
    }

    /// Ids of performance suggestions not to show again.
    static var settledSuggestions: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.settledSuggestions) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.settledSuggestions) }
    }

    /// Ids of performance suggestions the pill has already pointed at.
    static var announcedSuggestions: Set<String> {
        get { Set(defaults.stringArray(forKey: "announcedPerformanceSuggestions") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "announcedPerformanceSuggestions") }
    }

    /// What the performance advisor looks at, as the app is set up now.
    /// - Parameter engine: name of the engine loaded now, if any.
    static func performanceSetup(engine: String?, cohereInstalled: Bool, whisperModels: [String],
                                 languageModelAvailable: Bool) -> PerformanceAdvisor.Setup {
        PerformanceAdvisor.Setup(engine: engine, cohereInstalled: cohereInstalled, whisperModels: whisperModels,
                                 whisperModel: whisperModel, language: language, learn: learn, matchNames: matchNames,
                                 languageModelAvailable: languageModelAvailable)
    }

    /// While recording, a light Whisper model writes the words as they are said: the last few
    /// over the pill, all of them in the menu bar panel. The text that is pasted still comes from
    /// the main engine.
    static var livePreview: Bool { defaults.object(forKey: Key.livePreview) as? Bool ?? true }

    /// Tell apart the people in a meeting. Needs a model of its own (`EngineLocator.speakerModel`).
    static var tellSpeakers: Bool { defaults.bool(forKey: Key.tellSpeakers) }

    /// Keep what is copied, in the history next to the dictations.
    static var clipboardHistory: Bool { defaults.object(forKey: Key.clipboardHistory) as? Bool ?? true }

    /// The menu bar panel's switch: off, Musita doesn't listen to the key or the clipboard and
    /// lets go of its models.
    static var enabled: Bool {
        get { defaults.object(forKey: Key.enabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enabled) }
    }

    /// The releases whose news the user has already been shown (`NewsCatalog`).
    static var newsSeen: Set<String> {
        get { Set(defaults.stringArray(forKey: "newsSeen") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "newsSeen") }
    }

    /// The first-run guide (`WelcomeView`) was finished, or never needed.
    static var welcomeDone: Bool {
        get { defaults.bool(forKey: "welcomeDone") }
        set { defaults.set(newValue, forKey: "welcomeDone") }
    }

    /// The offer to paste by itself was turned down: the window doesn't make it again.
    static var pasteOfferDismissed: Bool {
        get { defaults.bool(forKey: "pasteOfferDismissed") }
        set { defaults.set(newValue, forKey: "pasteOfferDismissed") }
    }

    /// Musita was allowed to control every app the last time it looked.
    static var hadControl: Bool {
        get { defaults.bool(forKey: "hadControl") }
        set { defaults.set(newValue, forKey: "hadControl") }
    }

    static let clipboardURL = EngineLocator.supportFolder.appendingPathComponent("Clipboard.json")
    /// Images copied, one PNG each, next to `Clipboard.json`.
    static let clipboardFolder = EngineLocator.supportFolder.appendingPathComponent("Clipboard")
    static let learnedURL = EngineLocator.supportFolder.appendingPathComponent("Learned.json")
    static let dictionaryURL = EngineLocator.supportFolder.appendingPathComponent("Dictionary.md")
    static let snippetsURL = EngineLocator.supportFolder.appendingPathComponent("Snippets.json")
    static let historyURL = EngineLocator.supportFolder.appendingPathComponent("History.json")
    /// Here while the app has been asked to quit and finishes a dictation first; touched every
    /// moment, so scripts/build-app.sh can tell that from an app that hangs.
    static let finishingURL = EngineLocator.supportFolder.appendingPathComponent(".finishing")
    /// Locked by the copy of the app that is running: see `InstanceLock`.
    static let runningURL = EngineLocator.supportFolder.appendingPathComponent(".running")
    /// How long recent dictations took: timings only.
    static let performanceURL = EngineLocator.supportFolder.appendingPathComponent("Performance.json")

    /// The app's dictionary plus any other Markdown files in the same format:
    /// `defaults write io.github.taguirrer.musita extraDictionaries -array /path/one.md /path/two.md`
    static var dictionaryURLs: [URL] {
        let extra = defaults.stringArray(forKey: "extraDictionaries") ?? []
        return [dictionaryURL] + extra.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }
}
