import CryptoKit
import Foundation
import NaturalLanguage

/// What the app and the program that reads in the user's own voice (Voice/) tell each other. The
/// program gets an `Order` as JSON, says its pieces one after another and exits; what it answers is
/// for `Sound`.
public enum OwnVoice {
    /// All the model takes from a voice: how a short recording of it sounds, and what it says.
    public struct Voice: Codable, Equatable {
        public var codes: [[Int32]]
        public var who: [Float]
        public var text: [Int32]

        public init(codes: [[Int32]], who: [Float], text: [Int32]) {
            self.codes = codes
            self.who = who
            self.text = text
        }

        /// A voice kept in a file: AES-GCM (nonce, ciphertext, tag) over its JSON.
        public init(sealed: Data, key: SymmetricKey) throws {
            self = try JSONDecoder().decode(Voice.self, from: AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key))
        }
    }

    public struct Order: Codable, Equatable {
        public var voice: Voice
        public var pieces: [String]

        public init(voice: Voice, pieces: [String]) {
            self.voice = voice
            self.pieces = pieces
        }
    }

    public static let sampleRate = 24_000

    /// `text` in pieces the model says well: whole sentences, together while they are short. It
    /// loses the thread of long texts, and says a word on its own oddly.
    public static func pieces(of text: String, upTo limit: Int = 240) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if sentence.contains(where: { $0.isLetter || $0.isNumber }) { sentences += cut(sentence, upTo: limit) }
            return true
        }
        return sentences.reduce(into: []) { pieces, sentence in
            if let last = pieces.last, last.count + 1 + sentence.count <= limit {
                // A heading or an item of a list may have nothing at its end to pause at.
                pieces[pieces.count - 1] = last + (last.last.map { $0.isLetter || $0.isNumber } == true ? ". " : " ") + sentence
            } else {
                pieces.append(sentence)
            }
        }
    }

    /// A sentence too long to say in one go, cut after a comma or the like if there is one in its
    /// second half, otherwise between words.
    private static func cut(_ sentence: String, upTo limit: Int) -> [String] {
        var rest = Substring(sentence), parts: [String] = []
        while rest.count > limit {
            let head = rest.prefix(limit), half = head.index(head.startIndex, offsetBy: limit / 2)
            let end = head[half...].lastIndex { ",;:".contains($0) }.map(head.index(after:))
                ?? head.lastIndex(of: " ") ?? head.endIndex
            parts.append(String(rest[..<end]))
            rest = rest[end...].drop { $0 == " " }
        }
        return rest.isEmpty ? parts : parts + [String(rest)]
    }

    /// Puts together the sound the program sends: for each stretch, the number of its piece and how
    /// many samples it has, both 32-bit little-endian, and the samples, as 32-bit floats. One with
    /// none says that the piece is complete.
    public struct Sound {
        /// The pieces said to the end.
        public private(set) var complete = 0
        private var pending = Data()
        private var isSilent = true
        /// The model speaks at about half the loudness of macOS's voices.
        private static let gain: Float = 1.8
        private static let pause = [Float](repeating: 0, count: sampleRate / 4)
        /// Heard before the first sound, so as not to clip it.
        private static let lead = sampleRate / 20

        public init() {}

        /// The samples to play now. Each piece starts when its first sound does, as the model may
        /// take half a second to begin, and ends with a short pause.
        public mutating func add(_ data: Data) -> [Float] {
            pending.append(data)
            var samples: [Float] = []
            while pending.count >= 8 {
                let count = Int(pending.dropFirst(4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
                guard pending.count >= 8 + count * 4 else { break }
                if count == 0 {
                    complete += 1
                    isSilent = true
                    samples += Self.pause
                } else {
                    samples += heard(pending.dropFirst(8).prefix(count * 4).withUnsafeBytes { raw in
                        (0..<count).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
                    })
                }
                pending = Data(pending.dropFirst(8 + count * 4))
            }
            return samples
        }

        private mutating func heard(_ stretch: [Float]) -> [Float] {
            var stretch = stretch[...]
            if isSilent {
                guard let first = stretch.firstIndex(where: { abs($0) > 0.01 }) else { return [] }
                isSilent = false
                stretch = stretch[max(0, first - Self.lead)...]
            }
            return stretch.map { max(-1, min(1, $0 * Self.gain)) }
        }
    }
}
