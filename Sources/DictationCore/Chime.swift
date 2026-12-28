import Foundation

/// Musita's own two sounds, made here rather than read from files: a short breath of air
/// ("Seda"), noise through a narrow band-pass filter whose centre sweeps up when listening
/// starts and down when it ends, so it is almost a whistle of air.
public enum Chime: CaseIterable {
    case start, stop

    public static let sampleRate = 44_100.0
    public static let length = 0.21
    /// The filter's centre at the two ends of the sweep, in Hz.
    private static let low = 1200.0
    private static let high = 2800.0
    /// Narrow enough to hear a pitch in the air, wide enough to stay air.
    private static let q = 5.0

    private var sweep: (from: Double, to: Double) {
        switch self {
        case .start: return (Self.low, Self.high)
        case .stop: return (Self.high, Self.low)
        }
    }

    /// The chime, mono at `sampleRate`. The same samples every time: `ChimeRemover` finds the
    /// sound in a recording by them.
    public func samples() -> [Float] {
        let count = Int(Self.length * Self.sampleRate)
        let attack = Self.length * 0.3
        var samples = [Float](repeating: 0, count: count)
        // The same noise every time, so the sound never changes between plays.
        var seed: UInt64 = 0x5EDA
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        let (from, to) = sweep
        for index in 0..<count {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Double(seed >> 11) / Double(1 << 53) * 2 - 1
            // Band-pass (RBJ, 0 dB peak), its centre gliding exponentially along the sweep.
            let t = Double(index) / Self.sampleRate
            let centre = from * pow(to / from, t / Self.length)
            let w = 2 * .pi * centre / Self.sampleRate
            let alpha = sin(w) / (2 * Self.q)
            let a0 = 1 + alpha
            let y = (alpha * noise - alpha * x2 + 2 * cos(w) * y1 - (1 - alpha) * y2) / a0
            x2 = x1; x1 = noise; y2 = y1; y1 = y
            // Rises over the first third, then fades out to nothing.
            let envelope = t < attack ? t / attack : max(0, (Self.length - t) / (Self.length - attack))
            samples[index] = Float(1.44 * envelope * y)
        }
        return samples
    }
}
