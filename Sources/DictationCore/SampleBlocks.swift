import CryptoKit
import Foundation

/// How dictations are handed to the programs that train on them and examine the result: through a
/// pipe, so nothing that was said is written to disk nor shows among a program's arguments. Each
/// block is the length of its JSON, as a 32-bit little-endian number, the JSON, and as many 16-bit
/// little-endian samples as its "samples" says. `training/night/train.py` reads the same.
public enum SampleBlocks {
    public enum Failure: Error { case cutShort }

    /// A dictation, its audio at 16 kHz right after it.
    public struct Dictation: Codable, Equatable {
        public var text: String
        /// The language to ask the engine for; nil lets it tell.
        public var language: String?
        public var samples: Int

        public init(text: String, language: String?, samples: Int) {
            self.text = text
            self.language = language
            self.samples = samples
        }
    }

    public static func block<Head: Encodable>(_ head: Head, audio: [Float] = []) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let json = try encoder.encode(head)
        var data = withUnsafeBytes(of: UInt32(json.count).littleEndian) { Data($0) }
        data.append(json)
        audio.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    public static func dictation(_ text: String, language: String?, audio: [Float]) throws -> Data {
        try block(Dictation(text: text, language: language, samples: audio.count), audio: audio)
    }

    /// Reads blocks back, `read` giving up to that many bytes, and none at the end.
    public struct Reader {
        private let read: (Int) throws -> Data

        public init(_ read: @escaping (Int) throws -> Data) { self.read = read }

        private func exactly(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                let more = try read(count - data.count)
                guard !more.isEmpty else { throw Failure.cutShort }
                data.append(more)
            }
            return data
        }

        /// The next block's JSON, or nil when there are no more.
        public func head<Head: Decodable>(_ type: Head.Type) throws -> Head? {
            let first = try read(4)
            guard !first.isEmpty else { return nil }
            let length = first.count < 4 ? first + (try exactly(4 - first.count)) : first
            let count = length.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(type, from: exactly(count))
        }

        public func audio(_ samples: Int) throws -> [Float] { SampleBlocks.samples(try exactly(samples * 2)) }
    }

    /// Tells whether files are the same ones.
    public static func digest(_ parts: [Data]) -> String {
        var hash = SHA256()
        parts.forEach { hash.update(data: $0) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 16-bit little-endian samples as the engines take them.
    public static func samples(_ pcm: Data) -> [Float] {
        pcm.withUnsafeBytes { raw in
            (0..<raw.count / 2).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32767 }
        }
    }
}
