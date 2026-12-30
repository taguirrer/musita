import Foundation
import Testing
@testable import DictationCore

@Suite struct SpokenAddressTests {
    /// Each word a second long, one after the other.
    private func heard(_ text: String) -> (Heard, [Float]) {
        let words = text.split(separator: " ").enumerated().map { TimedWord(text: String($1), start: Double($0), end: Double($0) + 1) }
        return (Heard(text: text, words: words), [Float](repeating: 0.1, count: words.count * Audio.sampleRate))
    }

    /// What is written when the engine makes `clips` of the stretches it hears again, in order
    /// (the last one from then on), and how many it heard.
    private func settled(_ text: String, _ clips: String...) -> (text: String, words: [String], heard: Int) {
        let (before, samples) = heard(text)
        var count = 0
        let after = SpokenAddress.settle(before, in: samples) { _ in
            defer { count += 1 }
            return clips.isEmpty ? "" : clips[min(count, clips.count - 1)]
        }
        return (after.text, after.words.map(\.text), count)
    }

    @Test func putsTheSignBack() {
        let fixed = settled("Escribe a hola.empresa.com, por favor.", "En hola arroba empre")
        #expect(fixed.text == "Escribe a hola@empresa.com, por favor.")
        #expect(fixed.words == ["Escribe", "a", "hola@empresa.com,", "por", "favor."])
        #expect(fixed.heard == 1)
    }

    @Test func theFirstTryMayMissIt() {
        #expect(settled("Es marta94.gmail.com.", "De Marta 94.", "De Marta 94 arroba gmail").text == "Es marta94@gmail.com.")
    }

    @Test func leavesWebAddressesAlone() {
        for clip in ["Es clientes.empre", "clientes punto empresa", "", "Arroba es clientes.com"] {
            #expect(settled("La web es clientes.empresa.com ahora.", clip).text == "La web es clientes.empresa.com ahora.")
        }
    }

    @Test func onlyAsksAboutAddressesWithSomethingBeforeTheDomain() {
        for text in ["Mira empresa.com.", "Es www.empresa.com", "Escribe a ana@mail.empresa.com", "EE.UU. y la v1.2.3", "Bien... o no", "Hola."] {
            let same = settled(text, "ana arroba empresa")
            #expect(same.text == text)
            #expect(same.heard == 0, "\(text)")
        }
    }

    @Test func aDotInTheMailboxStays() {
        // The last join is asked about first.
        #expect(settled("Es tomás.Pérez.gmail.com.", "Pérez arroba gmail").text == "Es tomas.perez@gmail.com.")
        #expect(settled("Es ana.mail.empresa.com", "mail punto", "mail punto", "ana arroba mail").text == "Es ana@mail.empresa.com")
    }

    @Test func aHyphenMayHaveBeenTheSign() {
        #expect(settled("Es soporte-empresa.net", "soporte arroba").text == "Es soporte@empresa.net")
        #expect(settled("Es red-will.com", "red will").text == "Es red-will.com")
    }

    @Test func severalInOneText() {
        #expect(settled("A ana.uno.com y luis.dos.com hoy", "ana arroba uno", "luis arroba dos").text == "A ana@uno.com y luis@dos.com hoy")
    }

    @Test func knowsTheSignInOtherLanguages() {
        for clip in ["à Marthe Arrobas quin", "a Marta chiocciola", "to Marta at hard", "Marta arrova", "Marta@fer"] {
            #expect(SpokenAddress.saysAt(clip, after: "marta"), "\(clip)")
        }
        for clip in ["Marta arriba", "Marta punto", "arroba marta", "Escribe arroba"] {
            #expect(!SpokenAddress.saysAt(clip, after: "marta"), "\(clip)")
        }
    }

    @Test func hearsAroundTheJoinAndNotTheEnding() throws {
        let host = try #require(SpokenAddress.Host("hola.empresa.com"))
        let word = TimedWord(text: "hola.empresa.com", start: 10, end: 12)
        for stretch in host.stretches(around: 0, of: word) {
            #expect(stretch.lowerBound < 10 && stretch.lowerBound > 9.5)
            #expect(stretch.upperBound > 10.75 && stretch.upperBound < 11.4)
        }
    }

    @Test func joinsASignWrittenOut() {
        let joined = settled("Pon a info arroba empresa.com en copia")
        #expect(joined.text == "Pon a info@empresa.com en copia")
        #expect(joined.words == ["Pon", "a", "info@empresa.com", "en", "copia"])
        #expect(joined.heard == 0)
        #expect(settled("Cuando digo arroba escribe un punto").text == "Cuando digo arroba escribe un punto")
        #expect(settled("Es juan.perez arroba empresa.com").text == "Es juan.perez@empresa.com")
        #expect(settled("Todos los de arroba empresa.com").text == "Todos los de arroba empresa.com")
        // "at" is a word like any other.
        #expect(settled("We met at empresa.com").text == "We met at empresa.com")
    }

    @Test func withoutTimesNothingIsHeardAgain() {
        let text = "Es hola.empresa.com"
        #expect(SpokenAddress.settle(Heard(text: text), in: [], hear: { _ in "hola arroba" }).text == text)
    }
}
