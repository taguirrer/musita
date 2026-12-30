import CryptoKit
import Foundation
import Testing
@testable import DictationCore

@Suite struct OwnVoiceTests {
    @Test func shortSentencesGoTogether() {
        #expect(OwnVoice.pieces(of: "Ya está. ¿Lo subo ahora? Dime.") == ["Ya está. ¿Lo subo ahora? Dime."])
        #expect(OwnVoice.pieces(of: "Resumen\n\nTodo funciona.") == ["Resumen. Todo funciona."])
    }

    @Test func longTextIsCutBetweenSentences() {
        let sentence = "Esta frase tiene unas cuantas palabras para que ocupe algo más de sitio."
        let pieces = OwnVoice.pieces(of: Array(repeating: sentence, count: 10).joined(separator: " "))
        #expect(pieces.count == 4)
        #expect(pieces.allSatisfy { $0.count <= 240 && $0.hasSuffix("sitio.") })
        #expect(pieces.joined(separator: " ").components(separatedBy: sentence).count == 11)
    }

    @Test func aSentenceTooLongIsCutWithoutLosingAnything() {
        let words = (1...120).map { "palabra\($0)" }
        let withCommas = OwnVoice.pieces(of: words.joined(separator: ", "))
        #expect(withCommas.allSatisfy { $0.count <= 240 })
        #expect(withCommas.dropLast().allSatisfy { $0.hasSuffix(",") })
        #expect(withCommas.joined(separator: " ") == words.joined(separator: ", "))
        let plain = OwnVoice.pieces(of: words.joined(separator: " "))
        #expect(plain.allSatisfy { $0.count <= 240 })
        #expect(plain.joined(separator: " ") == words.joined(separator: " "))
        #expect(OwnVoice.pieces(of: String(repeating: "a", count: 500)).map(\.count) == [240, 240, 20])
    }

    @Test func whatCannotBeSaidIsLeftOut() {
        #expect(OwnVoice.pieces(of: "").isEmpty)
        #expect(OwnVoice.pieces(of: " \n—\n🎉 ").isEmpty)
    }

    private func frame(_ piece: UInt32, _ samples: [Float]) -> Data {
        var data = Data()
        for number in [piece, UInt32(samples.count)] { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    @Test func soundIsTheSameHoweverItArrives() {
        let sent = frame(0, [0.1, 0.2]) + frame(0, [0.3]) + frame(0, []) + frame(1, [-0.1, 0.9]) + frame(1, [])
        var whole = OwnVoice.Sound(), bits = OwnVoice.Sound()
        let atOnce = whole.add(sent)
        #expect(atOnce == sent.reduce(into: []) { $0 += bits.add(Data([$1])) })
        #expect(whole.complete == 2 && bits.complete == 2)
        #expect(atOnce.count == 5 + 2 * OwnVoice.sampleRate / 4)
        #expect(atOnce.max() == 1)  // louder, never past the top
    }

    @Test func aPieceStartsWithItsFirstSound() {
        var sound = OwnVoice.Sound()
        #expect(sound.add(frame(0, [Float](repeating: 0.001, count: 5000))).isEmpty)
        let samples = sound.add(frame(0, [Float](repeating: 0, count: 5000) + [0.5]))
        #expect(samples.count == OwnVoice.sampleRate / 20 + 1)
        #expect(sound.add(frame(0, [0, 0])).count == 2)  // a silence further on stays
        #expect(sound.complete == 0)
    }

    @Test func aVoiceIsReadOnlyWithItsKey() throws {
        let voice = OwnVoice.Voice(codes: [[1, 2], [3, 4]], who: [0.5], text: [7]), key = SymmetricKey(size: .bits256)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(voice), using: key).combined!
        #expect(try OwnVoice.Voice(sealed: sealed, key: key) == voice)
        #expect(throws: (any Error).self) { try OwnVoice.Voice(sealed: sealed, key: SymmetricKey(size: .bits256)) }
    }
}
