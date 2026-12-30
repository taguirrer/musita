import Foundation

/// The names the app's preferences are stored under: the app writes them, `musita-mcp` reads them.
public enum SettingKey {
    public static let engine = "engine"
    public static let whisperModel = "whisperModel"
    public static let language = "language"
    public static let hotkey = "hotkey"
    public static let cleanUp = "cleanUp"
    public static let takeBack = "takeBackCorrections"
    public static let sounds = "sounds"
    /// Named for what it did first, so whoever had it on keeps it.
    public static let lowerVolume = "pauseMusicWhileDictating"
    public static let history = "historyRetention"
    public static let inputDevice = "inputDeviceUID"
    public static let learn = "learnFromEdits"
    public static let matchNames = "matchNamesOnScreen"
    public static let checkNames = "checkNamesWithWhisper"
    public static let keepVoice = "keepVoiceForTraining"
    public static let trainAtNight = "trainAtNight"
    public static let autoUpdate = "autoUpdate"
    public static let updateBranch = "updateBranch"
    /// Performance suggestions the user turned down or already took.
    public static let settledSuggestions = "settledPerformanceSuggestions"
    public static let livePreview = "livePreview"
    public static let tellSpeakers = "tellSpeakersApart"
    public static let clipboardHistory = "clipboardHistory"
    public static let enabled = "enabled"
    public static let scratch = "panelScratch"
    public static let style = "style"
    public static let drawnOut = "writeDrawnOutVowels"
    public static let appRules = "appRules"
    public static let callAudio = "meetingCallAudio"
    public static let offerCalls = "offerToRecordCalls"
    public static let chatReading = "chatReading"
    public static let chatWaits = "chatWaitsForWord"
    public static let chatSending = "chatSending"
    public static let ownVoice = "readWithOwnVoice"
    /// AI assistants may read the dictations, the dictionary, the settings and the log, and not
    /// only the meetings.
    public static let assistantsReadMore = "assistantsReadMore"
    /// More dictionaries, set by hand: see the README.
    public static let extraDictionaries = "extraDictionaries"
}

/// One of the user's settings, described for an AI assistant.
public struct AppSetting {
    public enum Kind: Equatable {
        case toggle(standard: Bool)
        /// A word out of a few, a name or a code. `standard` is what it is until it is chosen.
        case text(standard: String)
        case list
        /// `AppRules`, as text.
        case appRules
    }

    public let key: String
    public let title: String
    /// What it does and what its values mean.
    public let detail: String
    public let kind: Kind

    /// What it is set to, and whether that is only because the user hasn't chosen.
    public func value(in defaults: UserDefaults) -> (text: String, isStandard: Bool) {
        switch kind {
        case let .toggle(standard):
            let chosen = defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
            return (chosen ?? standard ? "on" : "off", chosen == nil)
        case let .text(standard):
            let chosen = defaults.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
            return (chosen ?? standard, chosen == nil)
        case .list:
            let chosen = defaults.stringArray(forKey: key) ?? []
            return (chosen.isEmpty ? "none" : chosen.joined(separator: ", "), chosen.isEmpty)
        case .appRules:
            let rules = AppRules(json: defaults.string(forKey: key) ?? "").rules
            let chosen = rules.map { "\($0.name): \($0.writing.style.rawValue)" + ($0.writing.drawnOut ? " with drawn-out vowels" : "") }
            return (chosen.isEmpty ? "none" : chosen.joined(separator: "; "), chosen.isEmpty)
        }
    }

    /// In the order of the Settings window. What the app only keeps for itself isn't here, nor
    /// the text in its panel, which is the user's and not a setting.
    public static let all: [AppSetting] = [
        AppSetting(key: SettingKey.enabled, title: "Musita is on", detail: "The switch in the menu. Off, it doesn't listen to the key or the clipboard.", kind: .toggle(standard: true)),
        // General
        AppSetting(key: SettingKey.hotkey, title: "Dictation key", detail: "macOS virtual key code: 54 is right Command, 61 right Option, 62 right Control, 63 Fn.", kind: .text(standard: "54")),
        AppSetting(key: UILanguage.key, title: "Language of the app", detail: "es or en.", kind: .text(standard: UILanguage.system.rawValue)),
        AppSetting(key: SettingKey.cleanUp, title: "Clean up", detail: "Drops fillers and obeys \"new line\".", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.takeBack, title: "Understand corrections", detail: "\"Tuesday, no, Thursday\" writes \"Thursday\".", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.sounds, title: "Sounds", detail: "When listening starts and ends.", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.lowerVolume, title: "Lower the volume", detail: "Turns down what is playing while recording.", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.ownVoice, title: "Read with the user's own voice", detail: "Only if that voice has been made.", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.autoUpdate, title: "Update automatically", detail: "", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.updateBranch, title: "Update branch", detail: "Only for an app built from its source.", kind: .text(standard: UpdatePolicy.defaultBranch)),
        // Voice
        AppSetting(key: SettingKey.engine, title: "Engine", detail: "automatic (Cohere Transcribe if its model is here, then Whisper, then Apple's), cohere, whisper or apple.", kind: .text(standard: "automatic")),
        AppSetting(key: SettingKey.whisperModel, title: "Whisper model", detail: "File name.", kind: .text(standard: "the default one")),
        AppSetting(key: SettingKey.language, title: "Dictation language", detail: "", kind: .text(standard: "detected")),
        AppSetting(key: SettingKey.inputDevice, title: "Microphone", detail: "The device's id.", kind: .text(standard: "the Mac's default input")),
        AppSetting(key: SettingKey.livePreview, title: "Live words", detail: "Shows the words while they are said; needs its model.", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.offerCalls, title: "Transcribe calls", detail: "Records a meeting by itself when a call starts, unless cancelled.", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.callAudio, title: "Audio of a meeting besides the microphone", detail: "call (only the app with the call), everything or off.", kind: .text(standard: "call")),
        AppSetting(key: SettingKey.tellSpeakers, title: "Tell people apart in meetings", detail: "Needs its model.", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.chatReading, title: "Chat mode: what is read of each answer", detail: "gist, claude (a summary Claude writes) or whole.", kind: .text(standard: "gist")),
        AppSetting(key: SettingKey.chatSending, title: "Chat mode: what sends a message", detail: "word (saying \"send\"), quiet (2.5 s of silence) or quietLonger (4 s).", kind: .text(standard: "word")),
        AppSetting(key: SettingKey.chatWaits, title: "Chat mode: wait for \"start writing\"", detail: "After each answer.", kind: .toggle(standard: false)),
        // Style
        AppSetting(key: SettingKey.style, title: "Style", detail: "asIs, formal, semiFormal or casual.", kind: .text(standard: "asIs")),
        AppSetting(key: SettingKey.drawnOut, title: "Write drawn-out vowels", detail: "\"Síííí\".", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.appRules, title: "Style by app", detail: "The apps with a style of their own.", kind: .appRules),
        // Learning
        AppSetting(key: SettingKey.learn, title: "Learn from corrections", detail: "Notes the words fixed by hand after a dictation.", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.checkNames, title: "Check names", detail: "Whisper hears again the words that may be a misheard name; needs its model.", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.matchNames, title: "Names on screen", detail: "Spells names as they are written around the field; needs \"Learn from corrections\".", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.keepVoice, title: "Keep my voice for training", detail: "Keeps the audio of the dictations, encrypted. Turning it off deletes it.", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.trainAtNight, title: "Learn my voice", detail: "Trains the engine on the kept dictations while the Mac is idle.", kind: .toggle(standard: false)),
        AppSetting(key: SettingKey.extraDictionaries, title: "More dictionaries", detail: "Set by hand, outside the Settings window.", kind: .list),
        // Privacy
        AppSetting(key: SettingKey.history, title: "Keep history", detail: "forever, month (30 days), day (24 hours) or off.", kind: .text(standard: "forever")),
        AppSetting(key: SettingKey.clipboardHistory, title: "Clipboard history", detail: "", kind: .toggle(standard: true)),
        AppSetting(key: SettingKey.assistantsReadMore, title: "Assistants can read dictations too", detail: "With the dictionary, the settings and the log.", kind: .toggle(standard: false)),
    ]
}
