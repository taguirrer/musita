import Foundation
import Testing
@testable import DictationCore

@Suite struct SpeakersTests {
    /// Words half a second long, one after another from `start`.
    private func part(_ text: String, from start: Double, side: CallTranscript.Side = .others) -> CallTranscript.Part {
        let words = text.split(separator: " ").enumerated().map {
            TimedWord(text: String($1), start: start + Double($0) * 0.5, end: start + Double($0) * 0.5 + 0.5)
        }
        return .init(side, start: start, end: words.last?.end ?? start, text: text, words: words)
    }

    private func turn(_ speaker: Int, _ start: Double, _ end: Double) -> SpeakerTurn { SpeakerTurn(speaker: speaker, start: start, end: end) }

    private func lines(_ parts: [CallTranscript.Part], _ turns: [SpeakerTurn], _ side: CallTranscript.Side = .others) -> [String] {
        CallTranscript.telling(side, by: turns, in: parts).map { "\($0.speaker ?? 0) \($0.text)" }
    }

    @Test func aPieceIsCutWhereTheSpeakerChanges() {
        #expect(lines([part("¿Empezamos ya? Sí, vamos.", from: 10)], [turn(7, 9.8, 11), turn(3, 11, 12.2)]) == ["1 ¿Empezamos ya?", "2 Sí, vamos."])
    }

    @Test func theChangeFallsBetweenSentences() {
        // The turns are half a second late, and half a second early.
        let said = part("Eso está hecho. Pues seguimos con lo otro.", from: 0)
        for change in [1.0, 1.5, 2.0] {
            #expect(lines([said], [turn(1, 0, change), turn(2, change, 4)]) == ["1 Eso está hecho.", "2 Pues seguimos con lo otro."])
        }
    }

    @Test func aLoneWordInASentenceStaysInIt() {
        let turns = [turn(1, 0, 1), turn(2, 1, 1.5), turn(1, 1.5, 3), turn(2, 5, 8)]
        #expect(lines([part("mañana te mando los números nuevos", from: 0), part("Muy bien, gracias.", from: 5)], turns)
                == ["1 mañana te mando los números nuevos", "2 Muy bien, gracias."])
        // An answer of one word is one.
        #expect(lines([part("¿Vienes? Sí. Perfecto entonces.", from: 0)], [turn(1, 0, 0.5), turn(2, 0.5, 1), turn(1, 1, 2), turn(2, 5, 8)])
                == ["1 ¿Vienes?", "2 Sí.", "1 Perfecto entonces."])
    }

    @Test func oneVoiceIsNotNumbered() {
        let said = [part("Hola a todos.", from: 0)]
        #expect(CallTranscript.telling(.others, by: [], in: said) == said)
        #expect(CallTranscript.telling(.others, by: [turn(1, 0, 9)], in: said) == said)
        // A cough isn't somebody else.
        #expect(CallTranscript.telling(.others, by: [turn(1, 0, 9), turn(2, 1, 1.4)], in: said) == said)
        // Nor is a voice that said nothing that was written.
        #expect(CallTranscript.telling(.others, by: [turn(1, 0, 9), turn(2, 20, 25)], in: said) == said)
    }

    @Test func wordsOutsideAnyTurnGoToTheNearest() {
        #expect(lines([part("Vale.", from: 4), part("Adiós.", from: 9)], [turn(1, 0, 3), turn(2, 10, 12)]) == ["1 Vale.", "2 Adiós."])
        // Far from all of them.
        #expect(lines([part("Vale.", from: 50), part("Hola.", from: 1)], [turn(1, 0, 3), turn(2, 10, 12)]) == ["2 Vale.", "1 Hola."])
    }

    @Test func withoutTimesThePartStaysWhole() {
        let said = [CallTranscript.Part(.others, start: 0, end: 6, text: "Hola a todos."), .init(.others, start: 8, end: 9, text: "Hola.")]
        #expect(lines(said, [turn(1, 0, 4), turn(2, 4, 9)]) == ["1 Hola a todos.", "2 Hola."])
    }

    @Test func theOtherSideIsLeftAlone() {
        let mine = part("Hola, soy yo.", from: 2, side: .me)
        let told = CallTranscript.telling(.others, by: [turn(4, 0, 2), turn(2, 4, 6)], in: [part("Hola.", from: 0), mine, part("Buenas.", from: 4)])
        #expect(CallTranscript.text(told, me: "Tú", others: "Los demás", person: { "Persona \($0)" })
                == "[0:00:00] Persona 1: Hola.\n[0:00:02] Tú: Hola, soy yo.\n[0:00:04] Persona 2: Buenas.")
    }

    @Test func timesSurviveTheCutPauses() {
        let tone = { (seconds: Double) in (0..<Int(seconds * 16_000)).map { 0.2 * sin(Float($0) * 0.1) } }
        let quiet = { (seconds: Double) in [Float](repeating: 0, count: Int(seconds * 16_000)) }
        let piece = quiet(2) + tone(1) + quiet(3) + tone(1) + quiet(2)
        let (samples, kept) = SilenceTrimmer().cut(piece)
        #expect(samples == SilenceTrimmer().trim(piece))
        #expect(samples.count == kept.reduce(0) { $0 + $1.count })
        #expect(kept.count == 2)
        // The second tone starts 6 s in, and ends at 7.
        let end = Double(samples.count) / 16_000
        #expect(abs(SilenceTrimmer.original(end - 0.4, kept: kept) - 7) < 0.1)
        #expect(SilenceTrimmer.original(end + 5, kept: kept) == Double(kept[1].upperBound) / 16_000)

        let part = CallTranscript.Part(.me, piece: piece, at: 100, kept: kept, heard: Heard(text: "sí", words: [TimedWord(text: "sí", start: end - 1.35, end: end - 0.4)]))
        #expect(abs(part.words[0].start - 106) < 0.1)
        #expect(abs(part.start - 102) < 0.1)
        // Nothing to cut: the times are the same.
        #expect(SilenceTrimmer.original(0.7, kept: SilenceTrimmer().cut(tone(1)).kept) == 0.7)
    }
}
