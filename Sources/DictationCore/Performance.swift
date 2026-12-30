import Foundation

/// How long one dictation made the user wait. Timings only: never what was said.
public struct LatencySample: Codable, Equatable {
    public var date: Date
    /// The engine that transcribed it, as `Transcriber.name` says.
    public var engine: String
    /// Length of the recording.
    public var audioSeconds: Double
    /// From releasing the key to the text being ready to paste.
    public var waitSeconds: Double
    /// Part of `waitSeconds` spent settling words in doubt with the language model.
    public var choosingSeconds: Double

    public init(date: Date = Date(), engine: String, audioSeconds: Double, waitSeconds: Double, choosingSeconds: Double = 0) {
        self.date = date
        self.engine = engine
        self.audioSeconds = audioSeconds
        self.waitSeconds = waitSeconds
        self.choosingSeconds = choosingSeconds
    }
}

/// The waits of the last dictations, in a JSON file on this Mac (or in memory only).
public final class PerformanceLog {
    public private(set) var samples: [LatencySample] = []
    private let url: URL?
    private static let limit = 60

    public init(url: URL?) {
        self.url = url
        if let url {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            samples = SavedList.load(url, decoder)
        }
    }

    /// What is noted, for another program than the app that keeps it: the file isn't touched.
    public static func peek(_ url: URL) -> [LatencySample] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? SavedList.peek(url, decoder)) ?? []
    }

    public func add(_ sample: LatencySample) {
        samples.append(sample)
        if samples.count > Self.limit { samples.removeFirst(samples.count - Self.limit) }
        save()
    }

    public func clear() {
        samples = []
        save()
    }

    /// The recent waits with one engine: what changing to another would be compared against.
    public func summary(engine: String) -> LatencySummary {
        LatencySummary(samples.filter { $0.engine == engine }.suffix(LatencySummary.window))
    }

    private func save() {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(samples) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// The typical wait over the last dictations. Medians, so one slow dictation (the first after
/// the Mac wakes, say) doesn't move it.
public struct LatencySummary: Equatable {
    /// How many recent dictations are looked at.
    public static let window = 20
    /// Fewer than this says nothing yet.
    public static let enough = 5

    public var count: Int
    public var medianWait: Double
    public var slowWait: Double
    /// Median over the dictations that had words in doubt; 0 when none had.
    public var medianChoosing: Double

    public init<S: Sequence>(_ samples: S) where S.Element == LatencySample {
        let all = Array(samples)
        count = all.count
        let waits = all.map(\.waitSeconds).sorted()
        medianWait = Self.percentile(waits, 0.5)
        slowWait = Self.percentile(waits, 0.9)
        medianChoosing = Self.percentile(all.map(\.choosingSeconds).filter { $0 > 0 }.sorted(), 0.5)
    }

    public var isEnough: Bool { count >= Self.enough }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let position = fraction * Double(sorted.count - 1)
        let low = Int(position.rounded(.down)), high = Int(position.rounded(.up))
        return sorted[low] + (sorted[high] - sorted[low]) * (position - Double(low))
    }
}

/// The Mac the app runs on, as far as dictation cares.
public struct MachineProfile: Equatable {
    public var chip: String
    public var memoryGB: Int
    public var performanceCores: Int

    public init(chip: String, memoryGB: Int, performanceCores: Int) {
        self.chip = chip
        self.memoryGB = memoryGB
        self.performanceCores = performanceCores
    }

    public static let current: MachineProfile = {
        let memory = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())
        let cores = sysctlInt("hw.perflevel0.physicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount
        return MachineProfile(chip: sysctlString("machdep.cpu.brand_string") ?? "Mac", memoryGB: memory, performanceCores: cores)
    }()

    /// "Apple M1 · 8 GB".
    public var description: String { "\(chip) · \(memoryGB) GB" }

    /// What the hardware alone suggests, before any dictation has been timed. Memory decides:
    /// the speech model (1.6–2.3 GB) and the system's language model both live in it.
    public var tier: PerformanceTier {
        memoryGB < 12 ? .light : memoryGB < 24 ? .balanced : .full
    }

    /// Whether Cohere Transcribe is the engine to start with here, rather than Whisper turbo:
    /// faster and more accurate, but it takes more memory and knows fewer languages.
    /// - Parameter language: the user's, as in `Locale.preferredLanguages` ("es-ES").
    public func suitsCohere(language: String?) -> Bool {
        guard memoryGB >= 12 else { return false }
        guard let code = language?.split(whereSeparator: { "-_".contains($0) }).first else { return true }
        return Self.cohereLanguages.contains(code.lowercased())
    }

    /// The languages Cohere Transcribe 2.0 was trained on, as its model card lists them.
    public static let cohereLanguages: Set<String> = [
        "en", "fr", "de", "it", "es", "pt", "el", "nl", "pl", "zh", "ja", "ko", "vi", "ar",
    ]

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(cString: buffer).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }
}

/// How much the app should ask of this Mac.
public enum PerformanceTier: Int, Comparable, CaseIterable {
    /// Keep to the fastest path: fewer extras, the lighter model.
    case light
    case balanced
    /// Room for the extras: context from the screen, the more accurate model.
    case full

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// The tier the waits point to. Under `fast` the user doesn't feel the wait; over `slow`
    /// they do, every time.
    public init(wait: Double) {
        self = wait <= PerformanceAdvisor.fast ? .full : wait <= PerformanceAdvisor.slow ? .balanced : .light
    }

    public var title: String {
        switch self {
        case .light: return tr("Ligera", "Light")
        case .balanced: return tr("Equilibrada", "Balanced")
        case .full: return tr("Completa", "Full")
        }
    }
}

/// Reads the waits and the Mac and says which settings would make dictation feel better: fewer
/// extras where it is slow, more where there is room.
public enum PerformanceAdvisor {
    /// Seconds after release under which a dictation feels instant.
    public static let fast = 0.7
    /// Seconds after release over which it feels slow.
    public static let slow = 1.5
    /// Seconds the language model may take over a word in doubt before it is the slow part.
    public static let slowChoosing = 1.0

    /// What the app is set to now, and what this Mac has installed.
    public struct Setup: Equatable {
        /// `Transcriber.name` of the engine loaded now; nil while none is.
        public var engine: String?
        public var cohereInstalled: Bool
        /// File names of the Whisper models on disk, the default first.
        public var whisperModels: [String]
        /// The one chosen in Settings; nil uses the default.
        public var whisperModel: String?
        /// Code of the dictation language; nil detects it.
        public var language: String?
        public var learn: Bool
        public var matchNames: Bool
        public var languageModelAvailable: Bool

        public init(engine: String?, cohereInstalled: Bool, whisperModels: [String], whisperModel: String?,
                    language: String?, learn: Bool, matchNames: Bool, languageModelAvailable: Bool) {
            self.engine = engine
            self.cohereInstalled = cohereInstalled
            self.whisperModels = whisperModels
            self.whisperModel = whisperModel
            self.language = language
            self.learn = learn
            self.matchNames = matchNames
            self.languageModelAvailable = languageModelAvailable
        }

        var usesWhisper: Bool { engine?.hasPrefix("Whisper") ?? false }
        var usesCohere: Bool { engine?.hasPrefix("Cohere") ?? false }
        /// The Whisper model file in use, when Whisper is.
        var whisperFile: String? {
            guard usesWhisper else { return nil }
            return whisperModels.first { $0 == whisperModel } ?? whisperModels.first
        }
    }

    /// A setting to change; the window applies it.
    public enum Change: Equatable {
        /// An `EngineChoice` raw value.
        case engine(String)
        /// A Whisper model file name.
        case whisperModel(String)
        case learn(Bool)
        case matchNames(Bool)
    }

    public struct Suggestion: Equatable, Identifiable {
        /// Stable, so a suggestion turned down stays down.
        public var id: String
        public var title: String
        public var detail: String
        public var change: Change
        /// True when it makes dictation faster; false when it spends spare speed on extras.
        public var speedsUp: Bool
    }

    public struct Advice: Equatable {
        public var tier: PerformanceTier
        /// Whether `tier` comes from timed dictations (true) or from the hardware alone.
        public var measured: Bool
        public var summary: LatencySummary
        public var suggestions: [Suggestion]
    }

    public static func advise(_ setup: Setup, summary: LatencySummary, machine: MachineProfile) -> Advice {
        let measured = summary.isEnough
        let tier = measured ? PerformanceTier(wait: summary.medianWait) : machine.tier
        var out: [Suggestion] = []
        let catalan = setup.language == "ca"
        let turbo = setup.whisperModels.first { $0.contains("turbo") }
        let large = setup.whisperModels.first { $0.contains("large") && !$0.contains("turbo") }
        let choosingIsSlow = summary.medianChoosing > slowChoosing

        // Doing less, where it is slow.
        if setup.matchNames, tier == .light || choosingIsSlow {
            out.append(Suggestion(
                id: "matchNames.off",
                title: tr("Desactiva «Ajustar a nombres en pantalla»", "Turn off “Match names on screen”"),
                detail: tr("Lee lo escrito en la ventana en cada dictado", "Reads what is written in the window on every dictation"),
                change: .matchNames(false), speedsUp: true))
        }
        if tier == .light, let file = setup.whisperFile, !file.contains("turbo"), let turbo {
            out.append(Suggestion(
                id: "whisper.turbo",
                title: tr("Usa Whisper \(short(turbo))", "Use Whisper \(short(turbo))"),
                detail: tr("Varias veces más rápido que \(short(file)), casi igual de preciso", "Several times faster than \(short(file)), nearly as accurate"),
                change: .whisperModel(turbo), speedsUp: true))
        }
        if tier == .light, setup.usesWhisper, setup.cohereInstalled, !catalan, machine.memoryGB >= 12 {
            out.append(Suggestion(
                id: "engine.cohere",
                title: tr("Usa Cohere Transcribe", "Use Cohere Transcribe"),
                detail: tr("Unas tres veces más rápido que Whisper en este tipo de Mac", "About three times faster than Whisper on a Mac like this"),
                change: .engine("cohere"), speedsUp: true))
        }
        if tier == .light, setup.usesCohere, machine.memoryGB < 12, turbo != nil {
            out.append(Suggestion(
                id: "engine.whisper",
                title: tr("Prueba Whisper turbo", "Try Whisper turbo"),
                detail: tr("Ocupa 1,6 GB frente a 2,3 GB: con \(machine.memoryGB) GB, el Mac pagina menos", "Takes 1.6 GB against 2.3 GB: with \(machine.memoryGB) GB the Mac swaps less"),
                change: .engine("whisper"), speedsUp: true))
        }

        // Doing more, where there is room.
        if tier == .full {
            if !setup.learn {
                out.append(Suggestion(
                    id: "learn.on",
                    title: tr("Activa «Aprender de mis correcciones»", "Turn on “Learn from my edits”"),
                    detail: tr("Las palabras que corriges se anotan para entrenar el modelo", "Words you fix are noted to train the model"),
                    change: .learn(true), speedsUp: false))
            } else if !setup.matchNames, setup.languageModelAvailable, !choosingIsSlow {
                out.append(Suggestion(
                    id: "matchNames.on",
                    title: tr("Activa «Ajustar a nombres en pantalla»", "Turn on “Match names on screen”"),
                    detail: tr("Corrige nombres con los que ves escritos; aquí cabe sin notarse", "Fixes names to match those on screen; there is room for it here"),
                    change: .matchNames(true), speedsUp: false))
            }
            if let file = setup.whisperFile, file.contains("turbo"), let large, measured,
               summary.medianWait <= fast / 2, machine.memoryGB >= 16 {
                out.append(Suggestion(
                    id: "whisper.large",
                    title: tr("Usa Whisper \(short(large))", "Use Whisper \(short(large))"),
                    detail: tr("Más preciso que turbo; con esta velocidad, la espera seguirá siendo corta", "More accurate than turbo; at this speed the wait stays short"),
                    change: .whisperModel(large), speedsUp: false))
            }
        }
        return Advice(tier: tier, measured: measured, summary: summary, suggestions: out)
    }

    /// "0,4 s" or "0.4 s".
    public static func seconds(_ value: Double) -> String {
        tr(String(format: "%.1f s", value).replacingOccurrences(of: ".", with: ","), String(format: "%.1f s", value))
    }

    /// "ggml-large-v3-turbo.bin" → "large-v3-turbo".
    static func short(_ model: String) -> String {
        model.replacingOccurrences(of: "ggml-", with: "").replacingOccurrences(of: ".bin", with: "")
    }
}
