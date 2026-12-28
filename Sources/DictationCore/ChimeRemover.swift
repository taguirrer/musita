import Accelerate
import AVFoundation

/// Takes the start chime out of a recording. The chime says the microphone is listening, so it
/// sounds with the microphone open, and through speakers it is recorded.
///
/// Muting that stretch would lose the first word of whoever talks at once. But the chime is
/// always the same samples, so it is found by correlation, talking over it or not, and then
/// each frequency is turned down at each moment by how much of it is the chime (as echo
/// suppressors do). What is said over it stays. With headphones it isn't found, and nothing
/// is touched.
public final class ChimeRemover {
    /// The chime may be heard this long after it was asked for: the output takes its time.
    static let longestDelay = 0.7
    /// The room's echo after the chime.
    private static let tail = 0.15
    /// Below this likeness (0...1) it isn't the chime. In simulated rooms the chime gives 0.3
    /// and more, and speech or noise without it under 0.2.
    private static let likeness: Float = 0.25

    private static let frame = 512
    private static let hop = 128
    private static let bins = frame / 2 + 1

    /// How long after the chime is asked for a recording has to go on to hold all of it.
    public static let samplesNeeded = Int((longestDelay + Chime.length + tail) * Double(Audio.sampleRate)) + 2 * frame

    /// The chime as the recorder would hear it, at 16 kHz.
    let reference: [Float]
    private let energy: Float
    private let window: [Float]
    /// The chime's power by frame and frequency, room echo included.
    private let expected: [[Float]]
    /// The samples the frames cover, from one frame before the chime.
    private let span: Int
    private let forward: vDSP_DFT_Setup
    private let inverse: vDSP_DFT_Setup

    public init?(chime: Chime = .start) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Chime.sampleRate, channels: 1),
              let resampler = Resampler(from: format) else { return nil }
        // Some silence after it, so the resampler gives all of it back.
        let samples = chime.samples() + [Float](repeating: 0, count: 2048)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for index in samples.indices { channel[index] = samples[index] }
        let reference = Array(resampler.convert(buffer).prefix(Int(Chime.length * Double(Audio.sampleRate))))
        let energy = vDSP.sumOfSquares(reference)
        guard energy > 0 else { return nil }

        guard let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.frame), .FORWARD) else { return nil }
        guard let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.frame), .INVERSE) else {
            vDSP_DFT_DestroySetup(forward)
            return nil
        }
        self.forward = forward
        self.inverse = inverse
        self.reference = reference
        self.energy = energy
        // The square root of a Hann window, used before and after: together they add up evenly.
        let window = (0..<Self.frame).map { (0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(Self.frame))).squareRoot() }
        self.window = window
        let tail = Int(Self.tail * Double(Audio.sampleRate))
        span = (reference.count + tail + 2 * Self.frame) / Self.hop * Self.hop

        let padded = [Float](repeating: 0, count: Self.frame) + reference
            + [Float](repeating: 0, count: span - Self.frame - reference.count)
        var expected: [[Float]] = [], echo = [Float](repeating: 0, count: Self.bins)
        // An echo that fades 60 dB in 0.35 s, as in a furnished room, fed by 0.3 of the sound.
        let decay = pow(10, -6 * Float(Self.hop) / Float(Audio.sampleRate) / 0.35)
        for start in stride(from: 0, through: span - Self.frame, by: Self.hop) {
            let power = Self.power(Self.spectrum(padded, at: start, window: window, setup: forward))
            expected.append(zip(power, echo).map { $0 + $1 })
            for bin in 0..<Self.bins { echo[bin] = (echo[bin] + 0.3 * power[bin]) * decay }
        }
        self.expected = expected
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    /// Takes the chime out of `samples`, if it is there.
    /// - Parameter mark: how much had been recorded when the chime was asked for.
    /// - Returns: whether it was there.
    @discardableResult
    public func remove(from samples: inout [Float], after mark: Int) -> Bool {
        guard let (start, amplitude) = find(in: samples, after: mark) else { return false }
        let origin = start - Self.frame
        let heard = (0..<span).map { index in
            samples.indices.contains(origin + index) ? samples[origin + index] : 0
        }
        let spectra = stride(from: 0, through: span - Self.frame, by: Self.hop).map {
            Self.spectrum(heard, at: $0, window: window, setup: forward)
        }
        let powers = spectra.map(Self.power)
        // Frames past the end of the recording hold nothing to judge by.
        let whole = max(1, min(powers.count, (samples.count - origin - Self.frame) / Self.hop + 1))
        let gains = gains(Array(powers[..<whole]), limit: 10 * amplitude * amplitude)

        // What is taken out is rebuilt and subtracted, so the rest stays exactly as recorded.
        var removed = [Float](repeating: 0, count: span)
        for (number, spectrum) in spectra.enumerated() {
            var real = spectrum.real, imaginary = spectrum.imaginary
            for bin in 0..<Self.bins {
                // At least 34 dB are left on: nothing is ever wiped to digital zero.
                let left = max(1 - 8 * expected[number][bin] * gains[bin] / max(powers[number][bin], 1e-12), 0.0004)
                let taken = 1 - left.squareRoot()
                real[bin] *= taken
                imaginary[bin] *= taken
                if bin > 0, bin < Self.bins - 1 {
                    real[Self.frame - bin] *= taken
                    imaginary[Self.frame - bin] *= taken
                }
            }
            var outReal = [Float](repeating: 0, count: Self.frame), outImaginary = outReal
            vDSP_DFT_Execute(inverse, real, imaginary, &outReal, &outImaginary)
            // The inverse isn't scaled, and four overlapping windows add up to two.
            let scale = 1 / Float(Self.frame) / 2
            for index in 0..<Self.frame { removed[number * Self.hop + index] += outReal[index] * window[index] * scale }
        }
        for index in 0..<span where samples.indices.contains(origin + index) { samples[origin + index] -= removed[index] }
        return true
    }

    /// Where the chime starts and how loud it is against `reference`.
    private func find(in samples: [Float], after mark: Int) -> (start: Int, amplitude: Float)? {
        let mark = max(0, mark), length = reference.count
        guard samples.count > mark else { return nil }
        let lags = min(Int(Self.longestDelay * Double(Audio.sampleRate)), samples.count - mark)
        // Silence after the end: a very short recording may hold only part of the chime.
        var stretch = Array(samples[mark..<min(samples.count, mark + lags + length)])
        stretch += [Float](repeating: 0, count: lags + length - stretch.count)

        var match = [Float](repeating: 0, count: lags)
        vDSP_conv(stretch, 1, reference, 1, &match, 1, vDSP_Length(lags), vDSP_Length(length))
        var peak: Float = 0, at: vDSP_Length = 0
        vDSP_maxmgvi(match, 1, &peak, &at, vDSP_Length(lags))
        let start = Int(at)

        // How alike they are, counting only the frequencies the chime has: a voice's low ones
        // would hide it.
        let local = Self.highPassed(Array(stretch[start..<start + length]))
        let loudness = (vDSP.sumOfSquares(local) * energy).squareRoot()
        guard loudness > 0, peak / loudness >= Self.likeness else { return nil }
        return (mark + start, peak / energy)
    }

    /// Without what is well below the chime's 1.2–2.8 kHz.
    private static func highPassed(_ samples: [Float]) -> [Float] {
        // RBJ high-pass at 900 Hz, Q 0.7.
        let w = 2 * Double.pi * 900 / Double(Audio.sampleRate), alpha = sin(w) / 1.4, a0 = 1 + alpha
        let b = (1 + cos(w)) / 2 / a0
        guard var filter = vDSP.Biquad(coefficients: [b, -2 * b, b, -2 * cos(w) / a0, (1 - alpha) / a0],
                                       channelCount: 1, sectionCount: 1, ofType: Float.self) else { return samples }
        return filter.apply(input: samples)
    }

    /// How strongly the speaker, the room and the microphone pass each frequency (as power),
    /// from the quieter moments of the chime there: a voice over it only ever adds.
    /// - Parameter limit: no more than this, for when the voice never pauses.
    private func gains(_ powers: [[Float]], limit: Float) -> [Float] {
        let expected = expected[..<powers.count]
        let top = expected.lazy.map { $0.max() ?? 0 }.max() ?? 0
        return (0..<Self.bins).map { bin in
            let near = max(0, bin - 4)...min(Self.bins - 1, bin + 4)
            let loudest = expected.reduce(Float(0)) { max($0, $1[near].max() ?? 0) }
            guard loudest > 1e-5 * top else { return 0 }
            var ratios: [Float] = []
            for (heard, chime) in zip(powers, expected) {
                for index in near where chime[index] > 0.1 * loudest { ratios.append(heard[index] / chime[index]) }
            }
            guard !ratios.isEmpty else { return 0 }
            ratios.sort()
            return min(ratios[Int(0.3 * Float(ratios.count - 1))], limit)
        }
    }

    private static func spectrum(_ samples: [Float], at start: Int, window: [Float], setup: vDSP_DFT_Setup) -> (real: [Float], imaginary: [Float]) {
        let real = vDSP.multiply(samples[start..<start + frame], window)
        let imaginary = [Float](repeating: 0, count: frame)
        var outReal = imaginary, outImaginary = imaginary
        vDSP_DFT_Execute(setup, real, imaginary, &outReal, &outImaginary)
        return (outReal, outImaginary)
    }

    private static func power(_ spectrum: (real: [Float], imaginary: [Float])) -> [Float] {
        (0..<bins).map { spectrum.real[$0] * spectrum.real[$0] + spectrum.imaginary[$0] * spectrum.imaginary[$0] }
    }
}
