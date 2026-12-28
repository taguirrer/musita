import Foundation

/// Picks where to cut a recording that is still going, so each piece can be transcribed while
/// the user keeps talking: at the end only the last piece is left to do. A piece is cut at a
/// pause, never in the middle of a word if a pause can be found, and is never longer than the
/// stretch speech models handle best.
public struct Chunker {
    /// No cut before this much audio.
    public var shortest: TimeInterval = 20
    /// Always a cut by this much audio, pause or not.
    public var longest: TimeInterval = 30
    /// A silence at least this long, as between sentences, is cut at as soon as it is seen.
    public var sentencePause: TimeInterval = 0.6
    /// Near the longest, any silence this long will do, as between words.
    public var wordPause: TimeInterval = 0.2
    /// How near the longest a word pause starts to do.
    public var lastCall: TimeInterval = 2

    public init() {}

    /// Where to cut `pending`, the audio not yet sent, as a count of samples from its start;
    /// nil to wait for more. `carried` is how much audio held back from the last piece will go
    /// in front of it (`SentenceCarry`): the piece is that much shorter.
    public func cut(_ pending: ArraySlice<Float>, carried: TimeInterval = 0) -> Int? {
        let shortest = shortest - carried, longest = longest - carried
        let rate = Double(Audio.sampleRate), frame = SilenceTrimmer.frame
        guard Double(pending.count) >= shortest * rate else { return nil }
        let levels = SilenceTrimmer.levels(pending)
        guard !levels.isEmpty else { return nil }
        let threshold = SilenceTrimmer.threshold(levels)
        let first = Int(shortest * 50), last = min(levels.count, Int(longest * 50))
        guard first < last else { return nil }

        // The longest quiet stretch in the window; cut in its middle.
        var best: (start: Int, length: Int)?
        var index = first
        while index < last {
            guard levels[index] < threshold else { index += 1; continue }
            var end = index
            while end < last, levels[end] < threshold { end += 1 }
            if end - index > best?.length ?? 0 { best = (index, end - index) }
            index = end
        }
        let seconds = Double(pending.count) / rate
        if let best {
            let enough = seconds >= longest - lastCall ? wordPause : sentencePause
            if best.length >= Int(enough * 50) { return (best.start + best.length / 2) * frame }
        }
        // Talking without a breath: wait, unless the piece is as long as it may get.
        guard seconds >= longest else { return nil }
        let quietest = (first..<last).min { levels[$0] < levels[$1] } ?? last - 1
        return quietest * frame + frame / 2
    }

    public func cut(_ pending: [Float], carried: TimeInterval = 0) -> Int? { cut(pending[...], carried: carried) }
}
