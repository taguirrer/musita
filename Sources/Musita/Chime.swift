import AppKit
import DictationCore

extension Chime {
    private static let sounds: [Chime: NSSound] = Dictionary(uniqueKeysWithValues: allCases.compactMap { chime in
        NSSound(data: wav(chime.samples())).map { (chime, $0) }
    })

    func play(volume: Float) {
        guard let sound = Self.sounds[self] else { return }
        sound.stop()
        sound.volume = volume
        sound.play()
    }

    /// Cuts short whatever is still sounding.
    static func silence() {
        sounds.values.forEach { $0.stop() }
    }

    /// 16-bit mono WAV.
    private static func wav(_ samples: [Float]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate) * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for sample in samples { append(Int16(max(-1, min(1, sample)) * Float(Int16.max))) }
        return data
    }
}
