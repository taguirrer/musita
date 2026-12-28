import AVFoundation

/// Converts audio in any format to what the engines take: 16 kHz, mono, Float32.
public final class Resampler {
    /// The format it converts from.
    public let input: AVAudioFormat
    private let converter: AVAudioConverter
    private let output: AVAudioFormat

    public init?(from input: AVAudioFormat) {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Audio.sampleRate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        // An audio interface offers many inputs and the microphone is on the first. Mixing them
        // all down would bury it under the silent ones.
        if input.channelCount > 1 { converter.channelMap = [0] }
        self.input = input
        self.converter = converter
        self.output = output
    }

    public func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = converted.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(converted.frameLength)))
    }

    /// Reads a whole audio file (WAV, M4A, AIFF, …) as 16 kHz mono samples.
    public static func load(_ url: URL) throws -> [Float] {
        let file = try AudioFileReader(url)
        var samples: [Float] = []
        while let more = try file.read() { samples += more }
        return samples
    }
}

/// Reads an audio file, or the sound of a video, a stretch at a time as 16 kHz mono samples:
/// hours of audio needn't fit in memory.
public final class AudioFileReader {
    public let seconds: Double
    private let file: AVAudioFile
    private let mono: AVAudioFormat
    private let resampler: Resampler
    private static let chunk: AVAudioFrameCount = 1 << 16

    public init(_ url: URL) throws {
        file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1), let resampler = Resampler(from: mono) else {
            throw EngineError("can't convert \(url.lastPathComponent) to 16 kHz mono")
        }
        self.mono = mono
        self.resampler = resampler
        seconds = Double(file.length) / rate
    }

    /// The next few seconds; nil at the end.
    public func read() throws -> [Float]? {
        guard file.framePosition < file.length,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: Self.chunk) else { return nil }
        try file.read(into: buffer, frameCount: Self.chunk)
        guard buffer.frameLength > 0, let mixed = mix(buffer) else { return nil }
        return resampler.convert(mixed)
    }

    /// All channels together: a recorded call may have each side on its own.
    private func mix(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let channels = Int(buffer.format.channelCount), frames = Int(buffer.frameLength)
        guard channels > 1 else { return buffer }
        guard let mixed = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
              let from = buffer.floatChannelData, let to = mixed.floatChannelData?[0] else { return nil }
        mixed.frameLength = buffer.frameLength
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels { sum += from[channel][frame] }
            to[frame] = sum / Float(channels)
        }
        return mixed
    }
}

/// An audio file cut the way the app cuts a long dictation: at pauses, into pieces of 20–30 s.
public final class AudioPieces {
    public struct Piece {
        /// Where it starts in the file, in seconds.
        public let start: Double
        public let samples: [Float]
    }

    public var seconds: Double { reader.seconds }
    private let reader: AudioFileReader
    private let chunker = Chunker()
    private var pending: [Float] = []
    private var taken = 0
    private var ended = false

    public init(_ url: URL) throws { reader = try AudioFileReader(url) }

    /// - Parameter carried: seconds held back from the last piece, to be heard with this one.
    public func next(carried: TimeInterval = 0) throws -> Piece? {
        while true {
            // Looked at a second at a time, as while recording: the first good pause is the cut.
            var seen = min(pending.count, Int(max(0, chunker.shortest - carried)) * Audio.sampleRate)
            while seen < pending.count {
                seen = min(pending.count, seen + Audio.sampleRate)
                if let cut = chunker.cut(pending[..<seen], carried: carried) { return take(cut) }
            }
            if ended { return pending.isEmpty ? nil : take(pending.count) }
            if let more = try reader.read() { pending += more } else { ended = true }
        }
    }

    /// Whether the last piece has been handed out.
    public var isAtEnd: Bool { ended && pending.isEmpty }

    private func take(_ count: Int) -> Piece {
        let piece = Piece(start: Double(taken) / Double(Audio.sampleRate), samples: Array(pending[..<count]))
        pending.removeFirst(count)
        taken += count
        return piece
    }
}
