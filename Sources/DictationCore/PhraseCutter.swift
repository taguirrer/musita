import Foundation

/// Cuts a recording that is still going into phrases, each ending at a pause: in chat mode a phrase
/// is written, or obeyed, as soon as it is said. `Chunker` is for dictations, where nothing is
/// shown until the end and longer pieces are heard better.
public struct PhraseCutter {
    public enum Cut: Equatable {
        /// Nothing to do yet; whether someone seems to be talking.
        case wait(talking: Bool)
        /// No one has spoken: this much from the start can go.
        case drop(Int)
        /// A phrase, as samples from the start. What is before it is silence.
        case phrase(Range<Int>)
    }

    /// A silence this long ends a phrase. Shorter, and a breath would cut sentences in two.
    public var pause: TimeInterval = 0.9
    /// A phrase never gets longer: what speech models handle best.
    public var longest: TimeInterval = 28
    /// Below this, it is silence whatever the room.
    public var silenceLevel: Float = 0.004
    /// Kept around a phrase, so its first and last sounds aren't clipped.
    private let margin = 15
    /// Silence held on to while no one speaks, to know the room by.
    private let memory = 100

    public init() {}

    public func cut(_ pending: [Float]) -> Cut {
        let levels = SilenceTrimmer.levels(pending), frame = SilenceTrimmer.frame
        guard levels.count > margin else { return .wait(talking: false) }
        let threshold = max(SilenceTrimmer.threshold(levels), silenceLevel)
        let isLoud = levels.map { $0 >= threshold }
        // A single frame is a click.
        let sounds = isLoud.indices.filter { isLoud[$0] && ($0 > 0 && isLoud[$0 - 1] || $0 + 1 < isLoud.count && isLoud[$0 + 1]) }
        guard let first = sounds.first, let last = sounds.last else {
            return levels.count > memory * 2 ? .drop((levels.count - memory) * frame) : .wait(talking: false)
        }
        let start = max(0, first - margin)
        if levels.count - 1 - last >= Int(pause * 50) {
            return .phrase(start * frame..<min(levels.count, last + 1 + margin) * frame)
        }
        guard levels.count - start >= Int(longest * 50) else { return .wait(talking: true) }
        // Talking without a pause: at the quietest moment of the last few seconds.
        let late = levels.count - 250..<levels.count - 10
        let quietest = late.min { levels[$0] < levels[$1] } ?? levels.count - 1
        return .phrase(start * frame..<quietest * frame)
    }
}
