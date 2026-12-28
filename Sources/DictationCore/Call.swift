import Foundation
import NaturalLanguage

/// A program using the Mac's audio, as Core Audio lists it.
public struct AudioProcess: Equatable {
    /// Its number for Core Audio, not its PID.
    public let id: UInt32
    public let bundleID: String
    /// Where its program is.
    public let path: String
    public let usesMicrophone: Bool
    public let plays: Bool
    /// Its app is for making or playing music or video, which also listen and play at once.
    public let isStudio: Bool

    public init(id: UInt32, bundleID: String, path: String, usesMicrophone: Bool, plays: Bool, isStudio: Bool = false) {
        self.id = id
        self.bundleID = bundleID
        self.path = path
        self.usesMicrophone = usesMicrophone
        self.plays = plays
        self.isStudio = isStudio
    }

    /// What tells the app it belongs to: the outermost bundle its program is in, since calls are
    /// often played by a helper deep inside it (Teams, Chrome). Outside of any app, itself: every
    /// app with web pages has a WebKit process of its own, and they aren't one app.
    public var app: String { Self.bundle(of: path) ?? "process \(id)" }

    /// The outermost app a program is in, if it is in one.
    public static func bundle(of path: String) -> String? {
        var folders: [Substring] = []
        for folder in path.split(separator: "/") {
            folders.append(folder)
            if folder.hasSuffix(".app") { return "/" + folders.joined(separator: "/") }
        }
        return nil
    }

    /// Whether what an app listens to is the Mac's own sound and never the microphone, as a room
    /// equalizer's: Core Audio tells no difference, but macOS makes an app say why it wants each.
    /// - Parameter says: whether the app gives its reason under that key, in any of its languages.
    public static func hearsOnlyTheMac(says: (String) -> Bool) -> Bool {
        says("NSAudioCaptureUsageDescription") && !says("NSMicrophoneUsageDescription")
    }

    /// The parts of macOS that hold calls: FaceTime's (and the iPhone's), and Safari's pages.
    private static let systemCalls: Set<String> = ["com.apple.avconferenced", "com.apple.FaceTime", "com.apple.WebKit.GPU"]

    /// Whether it is holding a call: it listens and plays at once. macOS itself also does, as
    /// Siri, and so do the programs to record music.
    var isInCall: Bool {
        guard usesMicrophone, plays, !isStudio else { return false }
        return Self.systemCalls.contains(bundleID) || !["/System/", "/usr/"].contains { path.hasPrefix($0) }
    }
}

/// Finds the call among the programs using audio: an app that listens to the microphone and
/// plays sound at once. Once found it stays the call, as some let go of the microphone on mute.
public struct CallFinder {
    private var apps: Set<String> = []

    public init() {}

    /// The processes the call is heard through.
    /// - Parameter others: the programs using audio, without Musita.
    public mutating func processes(in others: [AudioProcess]) -> [UInt32] {
        for process in others where process.isInCall { apps.insert(process.app) }
        return others.filter { apps.contains($0.app) }.map(\.id).sorted()
    }
}

/// Tells when a call starts and ends from the programs using audio, looked at every few seconds.
public struct CallWatch {
    public enum Event: Equatable {
        case began(app: String)
        /// The app has let go of the microphone but still plays: the call is over and something
        /// else is on, or the user has muted in an app that closes the microphone for it.
        case doubtful(app: String)
        /// The app neither listens nor plays any more.
        case ended(app: String)
    }

    /// A call lasts at least this long: a voice message or a sound test doesn't.
    static let settles = 4.0
    /// Silent for this long, the call is over and not just changing headphones.
    static let ends = 6.0
    /// Without the microphone for this long, it may be over.
    static let doubts = 60.0

    /// The app holding a call now.
    public private(set) var current: String?
    /// The app of a call that may be over.
    private var doubted: String?
    private var candidate: (app: String, since: TimeInterval)?
    private var deafSince: TimeInterval?
    /// Since when the call's app neither listens nor plays; nil while it does either.
    public private(set) var silentSince: TimeInterval?

    public init() {}

    /// - Parameter others: the programs using audio, without Musita.
    public mutating func look(at others: [AudioProcess], now: TimeInterval) -> Event? {
        if let app = current ?? doubted {
            let its = others.filter { $0.app == app }
            let listens = its.contains(where: \.usesMicrophone), plays = its.contains(where: \.plays)
            silentSince = listens || plays ? nil : silentSince ?? now
            deafSince = listens ? nil : deafSince ?? now
            if let since = silentSince, now - since >= Self.ends {
                self = CallWatch()
                return .ended(app: app)
            }
            if current != nil {
                guard let since = deafSince, now - since >= Self.doubts else { return nil }
                current = nil
                doubted = app
                return .doubtful(app: app)
            }
        }
        guard let app = others.first(where: { $0.isInCall && $0.app == candidate?.app })?.app ?? others.first(where: \.isInCall)?.app else {
            candidate = nil
            return nil
        }
        if candidate?.app != app { candidate = (app, now) }
        guard let since = candidate?.since, now - since >= Self.settles else { return nil }
        self = CallWatch()
        current = app
        return .began(app: app)
    }
}

/// Where a meeting's recording is cut when its call ends. The call's app falls silent some
/// seconds before the call is known to be over, and the recording goes on for a while after
/// that. What is recorded from the silence on waits, without being transcribed, until it is
/// known whether it belongs to the meeting.
public struct CallCut {
    /// The first sample after the app fell silent, in each track.
    private var microphone: Int?
    private var call: Int?
    private var isOver = false

    public init() {}

    /// The call's app has fallen silent, at these samples of each track.
    public mutating func fellSilent(microphone: Int, call: Int?) {
        self = CallCut()
        self.microphone = max(0, microphone)
        self.call = call.map { max(0, $0) }
    }

    /// The call, or the meeting, goes on: what was waiting is part of it.
    public mutating func goesOn() { self = CallCut() }

    /// The call was over when its app fell silent.
    public mutating func ended() { isOver = microphone != nil }

    /// How long the recording is up to the end of the call, once it is over: its longer track,
    /// as a dead microphone leaves the other one alone.
    public var end: Int? { isOver ? max(microphone ?? 0, call ?? 0) : nil }

    /// What can be transcribed already of a track's samples, the first of which is number `start`.
    public func ready(_ samples: [Float], from start: Int, of side: CallTranscript.Side) -> [Float] {
        guard let mark = side == .me ? microphone : call else { return samples }
        return Array(samples.prefix(max(0, mark - start)))
    }

    /// The same as the recording stops: all there is, unless the call was over.
    public func rest(_ samples: [Float], from start: Int, of side: CallTranscript.Side) -> [Float] {
        isOver ? ready(samples, from: start, of: side) : samples
    }
}

/// The language a conversation is in, learned from what has been said. A few words, or a breath,
/// are too short to tell a language by, and an engine left to detect it writes them in any it
/// knows; the turns of a call are often that short.
public struct SpokenLanguage {
    /// Under this much speech, in seconds, the conversation's language is asked for.
    public static let short = 5.0
    private static let fewestWords = 15, share = 0.7

    private var words: [String: Int] = [:]

    public init() {}

    /// Takes note of a stretch long enough to tell.
    public mutating func heard(_ text: String) {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = LanguageGuard.offered.map { NLLanguage($0) }
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage?.rawValue else { return }
        words[language, default: 0] += text.split(whereSeparator: \.isWhitespace).count
    }

    /// The language nearly all has been said in, if both engines know it; nil while it isn't clear.
    public var usual: String? {
        let all = words.values.reduce(0, +)
        guard all >= Self.fewestWords, let most = words.max(by: { $0.value < $1.value }),
              Double(most.value) >= Self.share * Double(all), LanguageGuard.retryable.contains(most.key) else { return nil }
        return most.key
    }
}

/// Audio that comes and goes, kept in step with a clock: where none came there is silence, so
/// an index is always a moment. Indexes are counted from the start, whatever has been let go of.
public struct TimedTrack {
    /// Nearer than this to where the track ends, audio follows on: buffers don't come evenly.
    static let slack = Audio.sampleRate / 5

    private var samples: [Float] = []
    private var dropped = 0
    /// Loudness of each 20 ms from the start, kept when the audio is let go of: see `EchoGate`.
    /// Four hours are 3 MB.
    public private(set) var levels: [Float] = []

    public init() {}

    public var count: Int { dropped + samples.count }

    /// Adds audio that was heard at `position`.
    public mutating func append(_ more: [Float], at position: Int) {
        if position > count + Self.slack { fill(to: position) }
        samples += more
        measure()
    }

    /// Silence up to `position`, if there is nothing there yet.
    public mutating func fill(to position: Int) {
        guard position > count else { return }
        samples += [Float](repeating: 0, count: position - count)
        measure()
    }

    private mutating func measure() {
        let frame = SilenceTrimmer.frame
        while (levels.count + 1) * frame <= count {
            let start = levels.count * frame - dropped
            levels.append(Audio.rms(samples[max(0, start)..<start + frame]))
        }
    }

    public func samples(from start: Int) -> [Float] {
        let index = max(0, start - dropped)
        return index < samples.count ? Array(samples[index...]) : []
    }

    /// Lets go of the audio before `index`.
    public mutating func discard(upTo index: Int) {
        let count = min(samples.count, index - dropped)
        guard count > 0 else { return }
        samples.removeFirst(count)
        dropped += count
    }
}

/// Silences the microphone where all it hears is the others through the speakers, so their
/// words aren't written down as the user's too.
///
/// It learns how loud the call reaches the microphone: while the others talk the user is mostly
/// quiet, so the usual ratio between both is the echo's. With headphones that is the room's
/// noise, and nothing of the user's is near it. Where the microphone is clearly louder than the
/// echo would be, the user is talking, and it is left as it was, echo and all.
public struct EchoGate {
    /// Louder than this, the call may be heard back.
    private static let loud: Float = 0.01
    /// How much louder than the usual echo is the user.
    private static let margin: Float = 2.5
    /// The echo comes a little after the call plays, longer in a room or a Bluetooth speaker;
    /// both clocks may be a little off. In frames.
    private static let early = 3, late = 15
    /// Frames of the others talking to go by: the last minute, as the volume may change, and no
    /// fewer than a second.
    private static let memory = 3000, fewest = 50
    /// The user is talking if this much of the frames around are louder than the echo. In
    /// frames to each side.
    private static let around = 12, share = 0.35

    private var ratios: [Float] = []

    public init() {}

    /// - Parameters:
    ///   - microphone: audio from the microphone.
    ///   - call: the levels of the whole call.
    ///   - frame: the level in `call` that goes with the first audio in `microphone`.
    public func clean(_ microphone: [Float], call: [Float], from frame: Int) -> [Float] {
        let levels = SilenceTrimmer.levels(microphone), echoes = Self.echoes(call, from: frame, count: levels.count)
        let known = (ratios + Self.ratios(levels, echoes)).suffix(Self.memory).sorted()
        guard known.count >= Self.fewest else { return microphone }
        let usual = known[known.count / 2] * Self.margin
        let isUser = zip(levels, echoes).map { $0 > max($1 * usual, 0.002) }
        var cleaned = microphone
        for index in levels.indices where echoes[index] >= Self.loud {
            let near = isUser[max(0, index - Self.around)...min(levels.count - 1, index + Self.around)]
            guard Double(near.filter { $0 }.count) < Self.share * Double(near.count) else { continue }
            for sample in index * SilenceTrimmer.frame..<(index + 1) * SilenceTrimmer.frame { cleaned[sample] = 0 }
        }
        return cleaned
    }

    /// Remembers how the echo was in some audio, as given to `clean`, once done with it.
    public mutating func learn(_ microphone: ArraySlice<Float>, call: [Float], from frame: Int) {
        let levels = SilenceTrimmer.levels(microphone)
        ratios = Array((ratios + Self.ratios(levels, Self.echoes(call, from: frame, count: levels.count))).suffix(Self.memory))
    }

    private static func ratios(_ levels: [Float], _ echoes: [Float]) -> [Float] {
        zip(levels, echoes).compactMap { $1 >= loud ? $0 / $1 : nil }
    }

    /// The loudest the call was around each frame.
    private static func echoes(_ call: [Float], from frame: Int, count: Int) -> [Float] {
        (0..<count).map { index in
            let first = max(0, frame + index - late), last = min(call.count - 1, frame + index + early)
            return first <= last ? call[first...last].max() ?? 0 : 0
        }
    }
}

/// The transcript of a call: what the user said into the microphone and what the others said
/// through the Mac, in the order it was said.
public enum CallTranscript {
    public enum Side { case me, others }

    /// A stretch of one side, transcribed. Times in seconds from the start.
    public struct Part: Equatable {
        public var side: Side
        public var start: Double
        public var end: Double
        public var text: String
        /// When each word was said, on the same clock. Empty unless the speakers are told apart.
        public var words: [TimedWord]
        /// Which of the people on that side, from 1; nil when they aren't told apart.
        public var speaker: Int?

        public init(_ side: Side, start: Double, end: Double, text: String, words: [TimedWord] = [], speaker: Int? = nil) {
            self.side = side
            self.start = start
            self.end = end
            self.text = text
            self.words = words
            self.speaker = speaker
        }
    }

    /// A line covers at most this long, so its time still helps to find something.
    static let longestLine = 60.0

    /// A line per turn: "[0:12:05] Tú: …".
    /// - Parameter person: what to call each of the people told apart (`telling`), by number.
    public static func text(_ parts: [Part], me: String, others: String, person: (Int) -> String = { "\($0)" }) -> String {
        var lines: [Part] = []
        for part in withoutEcho(parts).sorted(by: { $0.start < $1.start }) {
            if let last = lines.last, last.side == part.side, last.speaker == part.speaker, part.end - last.start <= longestLine {
                lines[lines.count - 1].text += " " + part.text
                lines[lines.count - 1].end = part.end
            } else {
                lines.append(part)
            }
        }
        return lines.map { "[\(clock($0.start))] \($0.speaker.map(person) ?? ($0.side == .me ? me : others)): \($0.text)" }.joined(separator: "\n")
    }

    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }

    // MARK: Echo

    /// How far apart the same words may be on both sides.
    private static let echoReach = 2.0
    /// Words in a row that are also the others', to be taken for their echo. Fewer could be the
    /// user saying the same.
    private static let echoRun = 4

    /// Without headphones the microphone hears the others too: takes out of the user's side the
    /// words the others were saying at that moment. What the user said over them stays.
    static func withoutEcho(_ parts: [Part]) -> [Part] {
        let others = parts.filter { $0.side == .others }.sorted { $0.start < $1.start }
        return parts.compactMap { part in
            guard part.side == .me else { return part }
            let around = others.filter { $0.end >= part.start - echoReach && $0.start <= part.end + echoReach }
            guard !around.isEmpty else { return part }
            let heard = around.flatMap { words($0.text) }.map(plain)
            var part = part
            part.text = removing(heard, from: part.text)
            return part.text.isEmpty ? nil : part
        }
    }

    private static func removing(_ heard: [String], from text: String) -> String {
        let said = words(text), plainSaid = said.map(plain)
        var isEcho = [Bool](repeating: false, count: said.count)
        // run[j]: how many words in a row match, ending at the current one and heard[j - 1].
        var run = [Int](repeating: 0, count: heard.count + 1)
        for (index, word) in plainSaid.enumerated() {
            var next = [Int](repeating: 0, count: heard.count + 1)
            for (other, match) in heard.enumerated() where match == word && !word.isEmpty {
                next[other + 1] = run[other] + 1
                if next[other + 1] >= echoRun {
                    for back in 0..<next[other + 1] { isEcho[index - back] = true }
                }
            }
            run = next
        }
        guard isEcho.contains(true) else { return text }
        // A word or two left between echoes, or at an end, is the echo misheard.
        var index = 0
        while index < isEcho.count {
            guard !isEcho[index] else { index += 1; continue }
            let end = isEcho[index...].firstIndex(of: true) ?? isEcho.count
            if end - index <= 2 { for word in index..<end { isEcho[word] = true } }
            index = end
        }
        return zip(said, isEcho).filter { !$0.1 }.map(\.0).joined(separator: " ")
    }

    private static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    private static func plain(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
    }
}

extension Chunker {
    /// For one side of a call: cut where the speaker stops, so the turns of both sides can be
    /// put in order.
    public static var turns: Chunker {
        var chunker = Chunker()
        chunker.shortest = 4
        chunker.sentencePause = 1
        return chunker
    }
}

extension SilenceTrimmer {
    /// Where the sound starts and ends in a recording, in seconds; all of it if it is even.
    public static func speechSpan(_ samples: [Float]) -> (start: Double, end: Double) {
        let levels = levels(samples), whole = Audio.seconds(samples)
        guard !levels.isEmpty else { return (0, whole) }
        let threshold = threshold(levels)
        guard let first = levels.firstIndex(where: { $0 >= threshold }),
              let last = levels.lastIndex(where: { $0 >= threshold }) else { return (0, whole) }
        return (Double(first) / 50, Double(last + 1) / 50)
    }
}
