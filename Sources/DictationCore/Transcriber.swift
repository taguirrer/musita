import Foundation

/// A model held in memory, that `EngineSlot` lets go of.
public protocol LocalModel: AnyObject {
    /// Slow (about a second).
    func load() throws
    func unload()
}

/// A speech-to-text engine that runs on this Mac. Calls are made from one background queue,
/// never concurrently.
public protocol Transcriber: LocalModel {
    /// Shown in the menu and the log, e.g. "Cohere Transcribe 2.0".
    var name: String { get }
    /// Whether `vocabulary` biases recognition. Engines without it rely on the dictionary's
    /// corrections alone.
    var usesVocabulary: Bool { get }

    /// - Parameters:
    ///   - samples: 16 kHz mono audio.
    ///   - language: ISO 639-1 code, or nil to detect it.
    ///   - vocabulary: names and jargon to prefer.
    ///   - timings: also say when each word was said. Whisper may then word it slightly differently.
    func hear(_ samples: [Float], language: String?, vocabulary: [String], timings: Bool) throws -> Heard
}

extension Transcriber {
    public func transcribe(_ samples: [Float], language: String?, vocabulary: [String]) throws -> String {
        try hear(samples, language: language, vocabulary: vocabulary, timings: false).text
    }
}

/// What an engine made of some audio.
public struct Heard: Equatable, Sendable {
    public var text: String
    /// Empty unless asked for.
    public var words: [TimedWord]

    public init(text: String, words: [TimedWord] = []) {
        self.text = text
        self.words = words
    }
}

public struct EngineError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Audio {
    public static let sampleRate = 16_000

    public static func seconds(_ samples: [Float]) -> Double {
        Double(samples.count) / Double(sampleRate)
    }

    /// Loudest 100 ms of the recording, as RMS (0...1). Tells silence from speech before the
    /// model is asked to transcribe it: on silence, speech models invent text.
    public static func peakLevel(_ samples: [Float]) -> Float {
        let window = sampleRate / 10
        guard samples.count >= window else { return rms(samples[...]) }
        var peak: Float = 0
        var start = 0
        while start + window <= samples.count {
            peak = max(peak, rms(samples[start..<start + window]))
            start += window
        }
        return peak
    }

    /// Less sound than this is no word: a click, a tap on the desk. Speech models
    /// given one invent a word, and when left to detect the language, often in a language the
    /// user doesn't speak. A short word said softly ("sí", "ya") still has 0.1 s and more of
    /// sound well above the room; a click has a frame or two.
    public static let shortestSpeech: TimeInterval = 0.08

    /// How much of the recording is sound well above both its own background and `floor`
    /// (an RMS level below which anything is silence), in seconds.
    public static func soundSeconds(_ samples: [Float], floor: Float) -> Double {
        let levels = SilenceTrimmer.levels(samples)
        guard !levels.isEmpty else { return 0 }
        let threshold = max(SilenceTrimmer.threshold(levels), floor)
        return Double(levels.filter { $0 >= threshold }.count * SilenceTrimmer.frame) / Double(sampleRate)
    }

    /// Whether the recording may hold a word: loud enough somewhere, and for long enough.
    public static func mayHoldSpeech(_ samples: [Float], silenceLevel: Float) -> Bool {
        peakLevel(samples) >= silenceLevel && soundSeconds(samples, floor: silenceLevel) >= shortestSpeech
    }

    /// A voice detector is surer than this somewhere in what is said aloud, down to a lone "sí".
    /// A breath, a key or a knock stays below, and engines turn those into "Thank you." or
    /// "Oh my god!". Once is enough: losing a word is worse than an invented one.
    public static let voiceCertainty: Float = 0.3
    /// How much is looked at in one go: a dictation has a voice in the first stretch or two, and
    /// the rest needn't be waited for.
    static let voiceStretch = 3 * sampleRate

    /// Whether there may be a voice in `samples`.
    ///
    /// Each stretch is given to the detector twice over and only the second time counts. It goes
    /// by what it has heard so far, so at the start of a recording it is easily wrong both ways:
    /// the same breath got 0.47 or 0.92 depending on the silence put before it.
    /// - Parameter certainties: the detector: how sure it is of a voice (0...1) for each short
    ///   frame of some audio, or nil if it fails; then there may be one.
    public static func mayHoldVoice(_ samples: [Float], certainties: ([Float]) -> [Float]?) -> Bool {
        guard !samples.isEmpty else { return false }
        for start in stride(from: 0, to: samples.count, by: voiceStretch) {
            // The last stretch is as long as the others, so it is never a scrap.
            let end = min(samples.count, start + voiceStretch)
            let stretch = samples[max(0, end - voiceStretch)..<end]
            guard let heard = certainties(Array(stretch + stretch)) else { return true }
            if heard.dropFirst((heard.count - 1) / 2).contains(where: { $0 >= voiceCertainty }) { return true }
        }
        return false
    }

    public static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        return (sum / Float(samples.count)).squareRoot()
    }
}
