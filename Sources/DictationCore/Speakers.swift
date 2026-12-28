import Foundation

/// A stretch in which one of the people in a recording speaks. Times in seconds; those of
/// different people may overlap.
public struct SpeakerTurn: Equatable, Sendable {
    /// Whoever it is, the same number all through the recording.
    public var speaker: Int
    public var start: Double
    public var end: Double

    public init(speaker: Int, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

extension CallTranscript.Part {
    /// What was heard in a piece of the recording.
    /// - Parameters:
    ///   - start: where the piece starts, in seconds.
    ///   - kept: what the engine was given of it, which its times go by (`SilenceTrimmer.cut`).
    public init(_ side: CallTranscript.Side, piece: [Float], at start: Double, kept: [Range<Int>], heard: Heard) {
        let span = SilenceTrimmer.speechSpan(piece)
        self.init(side, start: start + span.start, end: start + span.end, text: heard.text, words: heard.words.map {
            TimedWord(text: $0.text, start: start + SilenceTrimmer.original($0.start, kept: kept),
                      end: start + SilenceTrimmer.original($0.end, kept: kept))
        })
    }
}

extension CallTranscript {
    /// Whoever speaks less than this in all is taken for a noise, or for somebody else misheard.
    private static let leastSpeech = 1.0
    /// How many words away a change of speaker may be moved, to fall between two sentences: the
    /// times of words and turns are each off by a fraction of a second.
    private static let reach = 2

    /// Cuts what one side said wherever another person starts to speak, and numbers the people
    /// from 1, in the order they first speak. Nothing changes if only one is heard there.
    public static func telling(_ side: Side, by turns: [SpeakerTurn], in parts: [Part]) -> [Part] {
        let spoken = turns.reduce(into: [Int: Double]()) { $0[$1.speaker, default: 0] += $1.end - $1.start }
        let turns = turns.filter { spoken[$0.speaker, default: 0] >= leastSpeech }
        guard Set(turns.map(\.speaker)).count > 1 else { return parts }

        var told = parts.flatMap { $0.side == side ? split($0, by: turns) : [$0] }
        var numbers: [Int: Int] = [:]
        for part in told.sorted(by: { $0.start < $1.start }) {
            if let speaker = part.speaker, numbers[speaker] == nil { numbers[speaker] = numbers.count + 1 }
        }
        guard numbers.count > 1 else { return parts }
        for index in told.indices { told[index].speaker = told[index].speaker.flatMap { numbers[$0] } }
        return told
    }

    private static func split(_ part: Part, by turns: [SpeakerTurn]) -> [Part] {
        // An engine that gives no times leaves the part in one piece, for whoever speaks most in it.
        let words = part.words.isEmpty ? [TimedWord(text: part.text, start: part.start, end: part.end)] : part.words
        var tokens = part.text.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.count != words.count { tokens = words.map { $0.text.trimmingCharacters(in: .whitespaces) } }
        let near = turns.filter { $0.end > part.start - 1 && $0.start < part.end + 1 }

        var who: [Int] = []
        for word in words { who.append(speaker(of: word, in: near.isEmpty ? turns : near, after: who.last)) }
        who = settled(who, tokens)

        var pieces: [Part] = []
        for (index, word) in words.enumerated() {
            if var last = pieces.last, last.speaker == who[index] {
                last.text += " " + tokens[index]
                last.words.append(word)
                last.end = max(last.end, word.end)
                pieces[pieces.count - 1] = last
            } else {
                var piece = Part(part.side, start: word.start, end: word.end, text: tokens[index], words: [word])
                piece.speaker = who[index]
                pieces.append(piece)
            }
        }
        return pieces
    }

    /// Who speaks most during a word, or nearest to it. If two talk at once, the one who already was.
    private static func speaker(of word: TimedWord, in turns: [SpeakerTurn], after last: Int?) -> Int {
        var overlaps: [Int: Double] = [:]
        for turn in turns { overlaps[turn.speaker, default: 0] += max(0, min(turn.end, word.end) - max(turn.start, word.start)) }
        let most = overlaps.values.max() ?? 0
        if most > 0 {
            if let last, overlaps[last, default: 0] >= most - 0.01 { return last }
            return overlaps.filter { $0.value == most }.keys.min()!
        }
        func distance(_ turn: SpeakerTurn) -> Double { max(turn.start - word.end, word.start - turn.end) }
        return turns.min { distance($0) < distance($1) }!.speaker
    }

    /// Moves each change of speaker to the end of a sentence if there is one near, and drops a
    /// lone word given to somebody else in the middle of a sentence.
    private static func settled(_ who: [Int], _ tokens: [String]) -> [Int] {
        func endsSentence(before index: Int) -> Bool {
            index <= 0 || index >= tokens.count || tokens[index - 1].last { !"\"'»”’)".contains($0) }.map { ".?!…".contains($0) } == true
        }
        var who = who, index = 1
        while index < who.count {
            defer { index += 1 }
            guard who[index] != who[index - 1], !endsSentence(before: index) else { continue }
            let before = who[index - 1], after = who[index]
            let end = who[index...].firstIndex { $0 != after } ?? who.count
            let start = (who[..<index].lastIndex { $0 != before } ?? -1) + 1
            let near = (1...reach).flatMap { [index - $0, index + $0] }.first { $0 > start && $0 < end && endsSentence(before: $0) }
            if let near {
                for moved in min(near, index)..<max(near, index) { who[moved] = near < index ? after : before }
                index = max(near, index)
            } else if end - index == 1, end < who.count, who[end] == before {
                who[index] = before
            }
        }
        return who
    }
}
