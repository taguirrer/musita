import Foundation

/// An output's volume turned down for a dictation: where it was and where it was left. Kept on
/// disk while it lasts, so a volume left low by a crash can be put back.
public struct LoweredVolume: Codable, Equatable, Sendable {
    /// How much quieter it gets, in decibels: about a third less loud to the ear.
    public static let decibels: Float = 6.5
    /// How the Mac's own speakers spread their decibels over the scale of the volume keys,
    /// 0...1: that many, by the square root of the volume.
    private static let usualRange: Float = 63.5
    /// What is always left of the volume, on that scale: low as it may be, it doesn't go out.
    static let leastShare: Float = 0.5
    /// Outputs round the volume to steps of their own, up to 1/64.
    static let tolerance: Float = 0.02

    public let original: Float
    public let lowered: Float

    /// - Parameter quieter: the volume the output gives as `decibels` below `original`, if it can
    ///   tell. One that isn't below is no answer.
    public init(original: Float, quieter: Float?) {
        self.original = original
        let known = quieter.flatMap { $0 < original ? $0 : nil }
        lowered = max(known ?? Self.usuallyQuieter(than: original), original * Self.leastShare)
    }

    /// `decibels` below a volume, for an output that can't tell.
    private static func usuallyQuieter(than volume: Float) -> Float {
        let root = max(0, volume.squareRoot() - decibels / usualRange)
        return root * root
    }

    /// Whether someone moved the volume while it was lowered: then it is theirs, and stays.
    public func wasMoved(to volume: Float) -> Bool {
        abs(volume - lowered) > Self.tolerance
    }

    /// Whether a volume found later is this one, still low or on its way back up.
    public func explains(_ volume: Float) -> Bool {
        volume >= lowered - Self.tolerance && volume <= original + Self.tolerance
    }

    /// Whether a volume read halfway through a fade is the fade's own. An output may take a
    /// moment to report the last step, but only ever goes from the last volume read towards it;
    /// anything else is someone moving it.
    public static func fadeExplains(_ volume: Float, lastRead: Float, lastSet: Float) -> Bool {
        volume >= min(lastRead, lastSet) - tolerance && volume <= max(lastRead, lastSet) + tolerance
    }

    /// The volumes of a fade, the last one exactly `to`. It eases in and out, so neither end
    /// of it is heard as a step.
    public static func fade(from: Float, to: Float, steps: Int) -> [Float] {
        let steps = max(1, steps)
        return (1...steps).map { step in
            guard step < steps else { return to }
            let t = Float(step) / Float(steps)
            return from + (to - from) * t * t * (3 - 2 * t)
        }
    }
}
