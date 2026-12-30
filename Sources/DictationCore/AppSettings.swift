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
    /// AI assistants may read what was copied.
    public static let assistantsReadClipboard = "assistantsReadClipboard"
    /// AI assistants may change settings and use the app.
    public static let assistantsControl = "assistantsControl"
    /// More dictionaries, set by hand: see the README.
    public static let extraDictionaries = "extraDictionaries"
}

/// One of the user's settings, described for an AI assistant and with what it takes to change it.
public struct AppSetting {
    public enum Kind: Equatable {
        case toggle(standard: Bool)
        /// A word out of a few, a name or a code. `standard` is what it is until it is chosen.
        case text(standard: String)
        case list
        /// `AppRules`, as text.
        case appRules
    }

    /// When an assistant has to wait for the user's yes to change it. What records, keeps more of
    /// what the user says or copies, or deletes always asks; what needs a model that isn't here
    /// asks too, which only the app can tell.
    public enum Guard: Equatable {
        case never
        /// To set it to one of these.
        case to([String])
        case always
        /// An assistant can't: what code runs, what files are read, and its own permissions.
        case userOnly
    }

    public let key: String
    public let title: String
    /// The title in Spanish.
    let spanish: String
    /// What it does and what its values mean.
    public let detail: String
    public let kind: Kind
    /// The values it can have, if they are a few.
    let options: [String]?
    public let asks: Guard

    init(_ key: String, _ title: String, _ spanish: String, _ detail: String = "", _ kind: Kind,
         options: [String]? = nil, asks: Guard = .never) {
        self.key = key
        self.title = title
        self.spanish = spanish
        self.detail = detail
        self.kind = kind
        self.options = options
        self.asks = asks
    }

    public var isToggle: Bool { if case .toggle = kind { return true } else { return false } }

    /// As the Settings window calls it, for the user.
    public var name: String { tr(spanish, title) }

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

    /// What an assistant can write for a text that isn't chosen by the user: the Mac's language,
    /// its usual microphone…
    public static let standardValue = "default"

    /// A value as an assistant wrote it, the way the app stores it: "on" or "off" for a switch, and
    /// for the rest the text, empty for the standard one. Throws what to tell the assistant.
    public func parse(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines), lower = value.lowercased()
        switch kind {
        case .toggle:
            if ["on", "true", "yes", "1"].contains(lower) { return "on" }
            if ["off", "false", "no", "0"].contains(lower) { return "off" }
            throw EngineError("\(key) is a switch: set it to on or off")
        case .text:
            if lower == Self.standardValue { return "" }
            guard !value.isEmpty else { throw EngineError("\(key) needs a value, or \"\(Self.standardValue)\"") }
            guard let options else { return value }
            if let option = options.first(where: { $0.lowercased() == lower }) { return option }
            throw EngineError("\(key) can't be '\(value)': use one of \(options.joined(separator: ", "))")
        case .list, .appRules:
            throw EngineError("\(key) isn't changed with change_setting")
        }
    }

    /// Whether to wait for the user's yes before setting it to `value`, as `parse` returns it.
    public func asks(toSet value: String) -> Bool {
        switch asks {
        case .never: return false
        case let .to(values): return values.contains(value)
        case .always, .userOnly: return true
        }
    }

    /// Those an assistant can change one by one, with the user's leave.
    public static let changeable = all.filter { $0.asks != .userOnly && $0.kind != .appRules && $0.kind != .list }

    /// In the order of the Settings window. What the app only keeps for itself isn't here, nor
    /// the text in its panel, which is the user's and not a setting.
    public static let all: [AppSetting] = [
        // Off, everything stops; on, the clipboard and the calls are watched again.
        AppSetting(SettingKey.enabled, "Musita", "Musita", "The switch in the menu. Off, it doesn't listen to the key or the clipboard.", .toggle(standard: true), asks: .to(["on"])),
        // General
        AppSetting(SettingKey.hotkey, "Dictation key", "Tecla de dictado", "macOS virtual key code: 54 is right Command, 61 right Option, 62 right Control, 63 Fn.", .text(standard: "54")),
        AppSetting(UILanguage.key, "Language of the app", "Idioma de la app", "es or en.", .text(standard: UILanguage.system.rawValue), options: UILanguage.allCases.map(\.rawValue)),
        AppSetting(SettingKey.cleanUp, "Clean up", "Limpiar", "Drops fillers and obeys \"new line\".", .toggle(standard: true)),
        AppSetting(SettingKey.takeBack, "Understand corrections", "Entender correcciones", "\"Tuesday, no, Thursday\" writes \"Thursday\".", .toggle(standard: true)),
        AppSetting(SettingKey.sounds, "Sounds", "Sonidos", "When listening starts and ends.", .toggle(standard: true)),
        AppSetting(SettingKey.lowerVolume, "Lower the volume", "Bajar el volumen", "Turns down what is playing while recording.", .toggle(standard: false)),
        AppSetting(SettingKey.ownVoice, "Read with my own voice", "Leer con mi voz", "Only if that voice has been made.", .toggle(standard: false)),
        AppSetting(SettingKey.autoUpdate, "Update automatically", "Actualizar automáticamente", "", .toggle(standard: true), asks: .always),
        AppSetting(SettingKey.updateBranch, "Update branch", "Rama", "Only for an app built from its source.", .text(standard: UpdatePolicy.defaultBranch), asks: .userOnly),
        // Voice
        AppSetting(SettingKey.engine, "Engine", "Motor", "automatic (Cohere Transcribe if its model is here, then Whisper, then Apple's), cohere, whisper or apple.", .text(standard: "automatic"), options: ["automatic", "cohere", "whisper", "apple"]),
        AppSetting(SettingKey.whisperModel, "Whisper model", "Modelo de Whisper", "File name.", .text(standard: "the usual one")),
        AppSetting(SettingKey.language, "Dictation language", "Idioma de dictado", "es, en, ca (only with Whisper), fr, de, it or pt.", .text(standard: "detected"), options: LanguageGuard.offered),
        AppSetting(SettingKey.inputDevice, "Microphone", "Micrófono", "Its name or its id.", .text(standard: "the Mac's own choice")),
        AppSetting(SettingKey.livePreview, "Live words", "Palabras en vivo", "Shows the words while they are said; needs its model.", .toggle(standard: true)),
        AppSetting(SettingKey.offerCalls, "Transcribe calls", "Transcribir llamadas", "Records a meeting by itself when a call starts, unless cancelled.", .toggle(standard: true), asks: .to(["on"])),
        AppSetting(SettingKey.callAudio, "Audio of the call", "Audio de la llamada", "What a meeting records besides the microphone: call (only the app with the call), everything or off.", .text(standard: "call"), options: ["call", "everything", "off"], asks: .to(["", "call", "everything"])),
        AppSetting(SettingKey.tellSpeakers, "Tell people apart", "Distinguir a las personas", "In meetings; needs its model.", .toggle(standard: false)),
        AppSetting(SettingKey.chatReading, "Chat: what it reads you", "Charla: qué te lee", "gist, claude (a summary Claude writes) or whole.", .text(standard: "gist"), options: ["gist", "claude", "whole"]),
        AppSetting(SettingKey.chatSending, "Chat: send", "Charla: enviar", "What sends a message in chat mode: word (saying \"send\"), quiet (2.5 s of silence) or quietLonger (4 s).", .text(standard: "word"), options: ["word", "quiet", "quietLonger"]),
        AppSetting(SettingKey.chatWaits, "Chat: wait for “start writing”", "Charla: esperar a «escribe»", "After each answer.", .toggle(standard: false)),
        // Style
        AppSetting(SettingKey.style, "Style", "Estilo", "asIs, formal, semiFormal or casual.", .text(standard: "asIs"), options: Style.allCases.map(\.rawValue)),
        AppSetting(SettingKey.drawnOut, "Drawn-out sounds", "Sonidos alargados", "A held \"sí\" is written \"síííí\".", .toggle(standard: false)),
        AppSetting(SettingKey.appRules, "Style by app", "Estilo por app", "The apps with a style of their own.", .appRules),
        // Learning
        AppSetting(SettingKey.learn, "Learn from my edits", "Aprender de mis correcciones", "Notes the words fixed by hand after a dictation.", .toggle(standard: true)),
        AppSetting(SettingKey.checkNames, "Check names", "Revisar nombres", "Whisper hears again the words that may be a misheard name; needs its model.", .toggle(standard: false)),
        AppSetting(SettingKey.matchNames, "Match names on screen", "Ajustar a nombres en pantalla", "Spells names as they are written around the field; needs learnFromEdits.", .toggle(standard: false)),
        AppSetting(SettingKey.keepVoice, "Keep my voice for training", "Guardar mi voz para entrenar", "Keeps the audio of the dictations, encrypted. Turning it off deletes it.", .toggle(standard: false), asks: .always),
        AppSetting(SettingKey.trainAtNight, "Learn my voice", "Aprender mi voz", "Trains the engine on the kept dictations while the Mac is idle. Turning it on keeps them, and downloads what it needs.", .toggle(standard: false), asks: .to(["on"])),
        AppSetting(SettingKey.extraDictionaries, "More dictionaries", "Más diccionarios", "Set by hand, outside the Settings window.", .list, asks: .userOnly),
        // Privacy
        AppSetting(SettingKey.history, "Keep history", "Guardar historial", "forever, month (30 days), day (24 hours) or off. A shorter one deletes what is older.", .text(standard: "forever"), options: HistoryStore.Retention.allCases.map(\.rawValue), asks: .always),
        AppSetting(SettingKey.clipboardHistory, "Clipboard history", "Historial del portapapeles", "", .toggle(standard: true), asks: .to(["on"])),
        AppSetting(SettingKey.assistantsReadMore, "Read my dictations too", "Leer también mis dictados", "Whether assistants can read the dictations, the dictionary, the settings and the log.", .toggle(standard: false), asks: .userOnly),
        AppSetting(SettingKey.assistantsReadClipboard, "Read the clipboard history", "Leer el portapapeles", "Whether assistants can read what was copied.", .toggle(standard: false), asks: .userOnly),
        AppSetting(SettingKey.assistantsControl, "Control Musita", "Controlar Musita", "Whether assistants can change settings and use the app.", .toggle(standard: false), asks: .userOnly),
    ]
}
