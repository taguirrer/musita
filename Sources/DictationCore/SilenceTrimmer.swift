import Foundation

/// Takes the long pauses out of a recording before it is transcribed. A dictation with a
/// sentence, half a minute of thinking and another sentence reaches the engine as two
/// sentences and a short breath between them: the engine's time grows with the audio it is
/// given, and on long silence speech models tend to invent words.
///
/// Speech is told from silence by loudness against the recording's own background noise, so a
/// quiet room and a noisy one both work. Pauses are shortened, never removed, so the engine
/// still hears where one sentence ends and the next begins; the quiet edges of words are kept.
public struct SilenceTrimmer {
    /// Pauses longer than this are shortened.
    public var longestPause: TimeInterval = 0.8
    /// What is left of a long pause: half at its start, half at its end.
    public var keptPause: TimeInterval = 0.4
    /// Silence kept before the first word and after the last.
    public var edge: TimeInterval = 0.2
    /// Quiet audio kept around speech, so soft starts and trailing consonants aren't clipped.
    public var hangover: TimeInterval = 0.15

    static let frame = Audio.sampleRate / 50  // 20 ms
    /// Short fade at each cut, so the joins don't click.
    static let fade = Audio.sampleRate / 200  // 5 ms

    public init() {}

    /// The recording with its long pauses shortened. Unchanged when there is nothing to cut.
    public func trim(_ samples: [Float]) -> [Float] { cut(samples).samples }

    /// The same, with the ranges of the recording that were kept, in order: see `original`.
    public func cut(_ samples: [Float]) -> (samples: [Float], kept: [Range<Int>]) {
        let whole = (samples, [0..<samples.count])
        let frames = samples.count / Self.frame
        guard frames > 2 else { return whole }
        let levels = Self.levels(samples)
        let threshold = Self.threshold(levels)

        var speech = levels.map { $0 >= threshold }
        let pad = Int(hangover * 50)
        let spoken = speech
        for index in spoken.indices where spoken[index] {
            for neighbour in max(0, index - pad)...min(frames - 1, index + pad) { speech[neighbour] = true }
        }
        guard let first = speech.firstIndex(of: true), let last = speech.lastIndex(of: true) else { return whole }

        // Frame ranges to keep: speech, plus a little of every pause.
        let edgeFrames = Int(edge * 50), longest = Int(longestPause * 50), half = Int(keptPause * 25)
        var keep: [Range<Int>] = []
        var start = max(0, first - edgeFrames)
        var index = first
        while index <= last {
            if speech[index] { index += 1; continue }
            var end = index
            while end <= last, !speech[end] { end += 1 }
            if end - index > longest {
                keep.append(start..<index + half)
                start = end - half
            }
            index = end
        }
        keep.append(start..<min(frames, last + 1 + edgeFrames))

        let kept = keep.reduce(0) { $0 + $1.count }
        // Whatever doesn't fill a whole frame at the end goes with the last range if it is kept.
        guard kept < frames || frames * Self.frame < samples.count else { return whole }

        var out: [Float] = [], ranges: [Range<Int>] = []
        out.reserveCapacity(kept * Self.frame)
        for (number, range) in keep.enumerated() {
            let from = range.lowerBound * Self.frame
            let to = range.upperBound == frames ? samples.count : range.upperBound * Self.frame
            var piece = Array(samples[from..<to])
            if number > 0 { fadeIn(&piece) }
            if number < keep.count - 1 { fadeOut(&piece) }
            out += piece
            ranges.append(from..<to)
        }
        return (out, ranges)
    }

    /// The moment of the recording that is at `seconds` once cut.
    /// - Parameter kept: what `cut` kept of it.
    public static func original(_ seconds: Double, kept: [Range<Int>]) -> Double {
        let rate = Double(Audio.sampleRate)
        var left = seconds * rate
        for range in kept {
            if left <= Double(range.count) { return (Double(range.lowerBound) + left) / rate }
            left -= Double(range.count)
        }
        return Double(kept.last?.upperBound ?? 0) / rate
    }

    /// Loudness of each 20 ms frame.
    static func levels(_ samples: ArraySlice<Float>) -> [Float] {
        let start = samples.startIndex
        return (0..<samples.count / frame).map { Audio.rms(samples[start + $0 * frame..<start + ($0 + 1) * frame]) }
    }

    static func levels(_ samples: [Float]) -> [Float] { levels(samples[...]) }

    /// The loudness that tells speech from the background, for frames of one recording.
    static func threshold(_ levels: [Float]) -> Float {
        // The background: a quiet frame, but not the very quietest (a dropout or digital zero).
        let sorted = levels.sorted()
        let noise = sorted[sorted.count / 10]
        let loudest = sorted[sorted.count - 1]
        // Clearly above the background; in a loud room, where that would reach the speech,
        // halfway between the two (on a log scale). Never below what is silence anyway (about
        // -54 dBFS), which a recording of pure digital silence would otherwise bring to zero.
        return max(min(max(noise * 3, 0.003), (noise * loudest).squareRoot()), 0.002)
    }

    private func fadeIn(_ piece: inout [Float]) {
        for index in 0..<min(Self.fade, piece.count) { piece[index] *= Float(index) / Float(Self.fade) }
    }

    private func fadeOut(_ piece: inout [Float]) {
        let count = min(Self.fade, piece.count)
        for index in 0..<count { piece[piece.count - 1 - index] *= Float(index) / Float(Self.fade) }
    }
}
