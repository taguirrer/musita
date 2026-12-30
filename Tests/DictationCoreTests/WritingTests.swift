import Foundation
import Testing
@testable import DictationCore

@Suite struct AppRulesTests {
    let whatsApp = AppRule(id: "net.whatsapp.WhatsApp", name: "WhatsApp", writing: Writing(style: .casual, drawnOut: true))

    @Test func anAppWithoutARuleIsWrittenAsTheRest() {
        let rules = AppRules([whatsApp]), rest = Writing(style: .semiFormal)
        #expect(rules.writing(in: "net.whatsapp.WhatsApp", otherwise: rest) == Writing(style: .casual, drawnOut: true))
        #expect(rules.writing(in: "com.microsoft.Outlook", otherwise: rest) == rest)
        #expect(rules.writing(in: nil, otherwise: rest) == rest)
    }

    @Test func survivesBeingSaved() {
        var rules = AppRules([whatsApp])
        #expect(AppRules(json: rules.json) == rules)
        rules.set(AppRule(id: whatsApp.id, name: "WhatsApp", writing: Writing()))
        #expect(rules.rules.count == 1 && rules.rules[0].writing == Writing())
        rules.remove(whatsApp.id)
        #expect(rules.rules.isEmpty)
    }

    @Test func aRuleItCannotReadDoesNotLoseTheRest() {
        let odd = #"{"id":"a","name":"A","writing":{"style":"pirate","drawnOut":true}}"#
        let good = AppRules([whatsApp]).json.dropFirst().dropLast()
        #expect(AppRules(json: "[\(odd),\(good)]").rules == [whatsApp])
        #expect(AppRules(json: "").rules.isEmpty)
        #expect(AppRules(json: "nonsense").rules.isEmpty)
    }
}

@Suite struct DrawnOutTests {
    /// A buzz at 120 Hz through two resonances, as a voice makes a vowel.
    static func vowel(_ first: Double, _ second: Double, seconds: Double, pitch: Double = 120) -> [Float] {
        var out = [Double](repeating: 0, count: Int(seconds * 16_000))
        var next = 0.0
        while Int(next) < out.count { out[Int(next)] = 1; next += 16_000 / pitch }
        for (frequency, width) in [(first, 80.0), (second, 110.0)] {
            let radius = exp(-Double.pi * width / 16_000), turn = 2 * radius * cos(2 * .pi * frequency / 16_000)
            var one = 0.0, two = 0.0
            for index in out.indices {
                let value = out[index] + turn * one - radius * radius * two
                (one, two) = (value, one)
                out[index] = value
            }
        }
        let peak = out.map(abs).max() ?? 1
        return out.map { Float($0 / peak * 0.3) }
    }

    static let silence = [Float](repeating: 0, count: 4800)

    @Test func hearsAHeldVowelAndNotAShortOne() {
        #expect(DrawnOut.sounds(in: Self.silence + Self.vowel(300, 2300, seconds: 0.2) + Self.silence).isEmpty)
        let held = DrawnOut.sounds(in: Self.silence + Self.vowel(300, 2300, seconds: 1.2) + Self.silence)
        #expect(held.count == 1)
        #expect(abs((held.first?.start ?? 0) - 0.3) < 0.1)
        #expect(abs((held.first?.seconds ?? 0) - 1.2) < 0.15)
    }

    @Test func noiseIsNoVowel() {
        var seed: UInt32 = 1
        let noise = (0..<32_000).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.4
        }
        #expect(DrawnOut.sounds(in: noise).isEmpty)
        #expect(DrawnOut.sounds(in: []).isEmpty)
        #expect(DrawnOut.sounds(in: [Float](repeating: 0, count: 32_000)).isEmpty)
    }

    @Test(arguments: [("i", 300.0, 2300.0), ("e", 470, 2000), ("a", 750, 1350), ("o", 490, 950), ("u", 330, 750)])
    func tellsVowelsApart(vowel: String, first: Double, second: Double) {
        let sound = DrawnOut.sounds(in: Self.vowel(first, second, seconds: 1)).first
        #expect(sound?.distances.min { $0.value < $1.value }?.key == Character(vowel))
    }

    @Test func aHumInAPauseIsNoVowel() {
        // The mains, at 50 Hz and its third, after a word: it was written "Españaaaaaa".
        let hum = (0..<20_000).map { index -> Float in
            let turn = 2 * Float.pi * 50 * Float(index) / 16_000
            return 0.1 * sin(turn) + 0.01 * sin(3 * turn)
        }
        let word = Self.vowel(750, 1350, seconds: 0.3)
        #expect(DrawnOut.sounds(in: word + hum).isEmpty)
        // A deep voice is still heard over it.
        let deep = zip(Self.vowel(750, 1350, seconds: 1.2, pitch: 85), hum).map { $0 + $1 }
        #expect(DrawnOut.sounds(in: Self.silence + deep + Self.silence).count == 1)
    }

    @Test func aVowelHeldWhileThinkingIsLeftAlone() {
        #expect(DrawnOut.sounds(in: Self.silence + Self.vowel(470, 2000, seconds: 0.8) + Self.silence).isEmpty)
    }

    func sound(_ vowel: Character, at start: Double, for seconds: Double = 1) -> DrawnOut.Sound {
        DrawnOut.Sound(start: start, seconds: seconds, distances: ["a": 1, "e": 1, "i": 1, "o": 1, "u": 1].merging([vowel: 0.1]) { $1 })
    }

    func written(_ text: String, _ sounds: [DrawnOut.Sound], starts: [Double]) -> String {
        let words = zip(text.split(separator: " "), starts).map { TimedWord(text: String($0), start: $1, end: $1 + 0.2) }
        return DrawnOut.apply(DrawnOut.stretches(sounds, words: words), to: text)
    }

    @Test func writesItAsItSounds() {
        #expect(written("Sí, claro.", [sound("i", at: 0.2)], starts: [0.1, 1.5]) == "Siiiii, claro.")
        #expect(written("Estás muy guapa hoy", [sound("a", at: 0.85)], starts: [0, 0.4, 0.65, 2]) == "Estás muy guaaaaapa hoy")
        #expect(written("No, NO", [sound("o", at: 0.1)], starts: [0, 1]) == "Nooooo, NO")
    }

    @Test func picksTheWordWhoseVowelSoundsLikeIt() {
        // The engine's times put the sound under "quiero"; an "u" can only be in "mucho".
        #expect(written("Te quiero mucho", [sound("u", at: 0.6)], starts: [0, 0.2, 0.75]) == "Te quiero muuuuucho")
    }

    @Test func leavesAcronymsAndFarSoundsAlone() {
        #expect(written("NASA", [sound("a", at: 0.2)], starts: [0]) == "NASA")
        #expect(written("Vale", [sound("a", at: 5)], starts: [0]) == "Vale")
        #expect(DrawnOut.stretches([sound("a", at: 0)], words: []).isEmpty)
    }

    @Test func findsTheRightOneOfSeveral() {
        let no = DrawnOut.Stretch(word: "no", occurrence: 1, letter: 1, count: 4)
        #expect(DrawnOut.apply([no], to: "No, no y no.") == "No, noooo y no.")
        #expect(DrawnOut.shifted([no], after: "Que no. No sé").first?.occurrence == 3)
        // Corrected or restyled away.
        #expect(DrawnOut.apply([no], to: "Sí, claro.") == "Sí, claro.")
    }

    @Test func longerIsMoreLetters() {
        #expect(DrawnOut.letters(for: 0.9) == 5)
        #expect(DrawnOut.letters(for: 1.5) == 7)
        #expect(DrawnOut.letters(for: 9) == 10)
    }

    @Test func takingItBackTeachesNothing() {
        let edits = EditDiff.edits(pasted: "Siiiii, claro que voy", edited: "Sí, claro que voy")
        #expect(edits.corrections.isEmpty && !edits.unexplained)
    }
}
