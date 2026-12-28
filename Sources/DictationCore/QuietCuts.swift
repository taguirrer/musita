import Foundation

/// Cuts long audio where it is quietest, so no word is split between two pieces.
public enum QuietCuts {
    /// Loudness is compared over stretches of this length.
    private static let window = Audio.sampleRate / 5

    /// `audio` in pieces of at most `longest` seconds. The pieces keep its indices.
    public static func pieces(of audio: ArraySlice<Float>, longest: Double) -> [ArraySlice<Float>] {
        var pieces: [ArraySlice<Float>] = [], rest = audio
        while Double(rest.count) > longest * Double(Audio.sampleRate) {
            let cut = firstCut(in: rest, longest: longest)
            pieces.append(rest[..<cut])
            rest = rest[cut...]
        }
        return pieces + [rest]
    }

    /// The middle of the quietest stretch in the last 60 % of the first `longest` seconds.
    public static func firstCut(in audio: ArraySlice<Float>, longest: Double) -> Int {
        let limit = Int(longest * Double(Audio.sampleRate))
        var start = audio.startIndex + limit * 2 / 5
        let end = min(audio.startIndex + limit, audio.endIndex)
        var quietest = (level: Float.infinity, start: start)
        while start + window <= end {
            let level = Audio.rms(audio[start..<start + window])
            if level < quietest.level { quietest = (level, start) }
            start += window
        }
        return min(quietest.start + window / 2, end)
    }
}
