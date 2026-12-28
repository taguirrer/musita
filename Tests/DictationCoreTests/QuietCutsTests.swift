import Testing
@testable import DictationCore

@Suite struct QuietCutsTests {
    /// Steady sound with silence over the given seconds.
    private func audio(seconds: Double, quiet: [ClosedRange<Double>]) -> [Float] {
        (0..<Int(seconds * Double(Audio.sampleRate))).map { index in
            let time = Double(index) / Double(Audio.sampleRate)
            return quiet.contains { $0.contains(time) } ? 0 : (index % 2 == 0 ? 0.3 : -0.3)
        }
    }

    @Test func leavesShortAudioWhole() {
        let samples = audio(seconds: 30, quiet: [])
        #expect(QuietCuts.pieces(of: samples[...], longest: 30).map(\.count) == [samples.count])
        #expect(QuietCuts.pieces(of: [], longest: 30).map(\.count) == [0])
    }

    @Test func cutsInThePausesAndLosesNothing() {
        let samples = audio(seconds: 70, quiet: [5...6, 20...21, 45...46])
        let pieces = QuietCuts.pieces(of: samples[...], longest: 30)
        #expect(pieces.count == 3)
        // Not at 5 s: a piece is never cut in its first 40 %.
        let cuts = pieces.dropFirst().map { Double($0.startIndex) / Double(Audio.sampleRate) }
        #expect((20...21).contains(cuts[0]))
        #expect((45...46).contains(cuts[1]))
        #expect(pieces.flatMap { $0 } == samples)
    }

    @Test func cutsSoundWithNoPauseWithinTheLongest() {
        let pieces = QuietCuts.pieces(of: audio(seconds: 95, quiet: [])[...], longest: 30)
        #expect(pieces.allSatisfy { !$0.isEmpty && $0.count <= 30 * Audio.sampleRate })
        #expect(pieces.reduce(0) { $0 + $1.count } == 95 * Audio.sampleRate)
    }
}
