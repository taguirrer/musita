import Foundation
import Testing
@testable import DictationCore

@Suite struct ChimeRemoverTests {
    private let remover = ChimeRemover()!
    private let mark = 1600
    /// Where the chime is heard: 0.14 s after it was asked for.
    private let start = 1600 + 2300

    private func noise(_ count: Int, level: Float, seed: UInt64 = 7) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * level
        }
    }

    /// The chime at `start`, with a few echoes, its loudest sample at `level`.
    private func chime(_ count: Int, level: Float) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for (delay, gain) in [(0, 1), (37, 0.4), (141, -0.3), (420, 0.2), (1100, 0.1)] as [(Int, Float)] {
            for (index, sample) in remover.reference.enumerated() where start + delay + index < count {
                out[start + delay + index] += sample * gain
            }
        }
        let loudest = out.map(abs).max()!
        return out.map { $0 / loudest * level }
    }

    /// Something like a voice: the harmonics of a gliding pitch, weaker the higher
    /// they are, in syllables.
    private func voice(_ count: Int, from: Int) -> [Float] {
        var phase: Float = 0
        return (0..<count).map { index in
            guard index >= from else { return 0 }
            let t = Float(index - from) / 16_000
            phase += 2 * .pi * (130 + 30 * sin(2 * .pi * 1.5 * t)) / 16_000
            let sum = (1...25).reduce(Float(0)) { $0 + sin(Float($1) * phase) / pow(Float($1), 1.5) }
            return 0.08 * sum * abs(sin(2 * .pi * 2.5 * t))
        }
    }

    private func sum(_ a: [Float], _ b: [Float]) -> [Float] { zip(a, b).map { $0 + $1 } }

    private func loudestFrame(_ samples: [Float]) -> Float { SilenceTrimmer.levels(samples).max()! }

    @Test func anEmptyRecordingIsLeftWithNoSound() {
        let room = noise(32_000, level: 0.001)
        var recording = sum(room, chime(32_000, level: 0.05))
        #expect(Audio.mayHoldSpeech(recording, silenceLevel: 0.004))
        #expect(remover.remove(from: &recording, after: mark))
        #expect(loudestFrame(recording) < 0.002)
        #expect(!Audio.mayHoldSpeech(recording, silenceLevel: 0.004))
    }

    @Test(arguments: [800, 3900, 5000]) func whatIsSaidOverItStays(from: Int) {
        let said = sum(noise(32_000, level: 0.001), voice(32_000, from: from))
        var recording = sum(said, chime(32_000, level: 0.05))
        #expect(remover.remove(from: &recording, after: mark))
        let stretch = start..<start + 5000
        let off = zip(recording[stretch], said[stretch]).map { $0 - $1 }
        // 20 dB under the voice.
        #expect(Audio.rms(off[...]) < 0.1 * Audio.rms(said[stretch]))
    }

    @Test func aRecordingWithoutItIsntTouched() {
        for recording in [noise(32_000, level: 0.01), voice(32_000, from: 1600), [Float](repeating: 0, count: 32_000), []] {
            var copy = recording
            #expect(!remover.remove(from: &copy, after: mark))
            #expect(copy == recording)
        }
    }

    @Test func aRecordingThatEndsInTheMiddleOfItIsCleanedToo() {
        let count = start + 2400
        var recording = sum(noise(count, level: 0.001), chime(count, level: 0.05))
        #expect(remover.remove(from: &recording, after: mark))
        #expect(recording.count == count)
        #expect(loudestFrame(recording) < 0.003)
    }

    @Test func theRestIsLeftAsItWas() {
        let before = sum(voice(48_000, from: 0), chime(48_000, level: 0.05))
        var recording = before
        remover.remove(from: &recording, after: mark)
        #expect(recording[..<(start - 520)] == before[..<(start - 520)])
        #expect(recording[(start + 8000)...] == before[(start + 8000)...])
    }
}
