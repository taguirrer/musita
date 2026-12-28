import Foundation
import NaturalLanguage
import Testing
@testable import DictationCore

@Suite struct SentenceCarryTests {
    /// One word a second, each 0.6 s long, but for the pauses given: word index → seconds before it.
    func heard(_ text: String, pauses: [Int: Double] = [:]) -> (heard: Heard, samples: [Float]) {
        var words: [TimedWord] = [], at = 0.0
        for (index, word) in text.split(separator: " ").enumerated() {
            at += pauses[index] ?? 0
            words.append(TimedWord(text: String(word), start: at, end: at + 0.6))
            at += 1
        }
        return (Heard(text: text, words: words), [Float](repeating: 0.1, count: Int(at * Double(Audio.sampleRate))))
    }

    @Test func holdsBackTheUnfinishedSentence() {
        var carry = SentenceCarry()
        let (text, samples) = heard("Ya lo he enviado. Quiero ver si es.")
        let kept = carry.settle(text, in: samples, isLast: false)
        #expect(kept.heard.text == "Ya lo he enviado.")
        #expect(kept.heard.words.count == 4)
        #expect(carry.text == "Quiero ver si es.")
        // Cut between the two words, and nothing lost.
        #expect(abs(carry.seconds - 4.2) < 0.01, "held \(carry.seconds) s")
        #expect(kept.samples.count + carry.audio.count == samples.count)
    }

    @Test func givesTheSentenceBackWhole() {
        var carry = SentenceCarry()
        let first = heard("Ya lo he enviado. Quiero ver si es.")
        var parts = [carry.settle(first.heard, in: first.samples, isLast: false).heard.text]
        let second = heard("Quiero ver si es una app nueva.")
        parts.append(carry.settle(second.heard, in: second.samples, isLast: true).heard.text)
        #expect(parts.joined(separator: " ") == "Ya lo he enviado. Quiero ver si es una app nueva.")
        #expect(carry.audio.isEmpty && carry.text.isEmpty)
    }

    @Test func cutsALongSentenceAtItsLongestPause() {
        var carry = SentenceCarry()
        let text = "uno dos tres cuatro cinco seis siete ocho nueve diez once doce trece catorce quince dieciséis"
        let (long, samples) = heard(text, pauses: [2: 3, 10: 0.5])
        // The pause before "tres" is longer but too far from the end.
        #expect(carry.settle(long, in: samples, isLast: false).heard.text.hasSuffix("nueve diez"))
        #expect(carry.text.hasPrefix("once"))
    }

    @Test func aSmallLetterAfterAFullStopGoesOn() {
        var carry = SentenceCarry()
        let (text, samples) = heard("Ya está. Quiero bicis, cascos, etc. que estén listos hoy")
        #expect(carry.settle(text, in: samples, isLast: false).heard.text == "Ya está.")
    }

    @Test func undoesTheCapitalOfAWordHeardMidSentence() {
        #expect(SentenceCarry.matchingCase(of: "una app que se instala.", in: "Una app que se instala sobre") == "una app que se instala sobre")
        #expect(SentenceCarry.matchingCase(of: "París es", in: "París es grande") == "París es grande")
        #expect(SentenceCarry.matchingCase(of: "¿cómo va", in: "¿Cómo va eso?") == "¿cómo va eso?")
        #expect(SentenceCarry.matchingCase(of: "una app", in: "La app") == "La app")
        #expect(SentenceCarry.matchingCase(of: "", in: "La app") == "La app")
    }

    @Test func anEllipsisIsNotAnEnd() {
        #expect(!SentenceCarry.endsSentence("en..."))
        #expect(!SentenceCarry.endsSentence("en…"))
        #expect(!SentenceCarry.endsSentence("etc,"))
        #expect(SentenceCarry.endsSentence("listo."))
        #expect(SentenceCarry.endsSentence("listo?\""))
        #expect(SentenceCarry.endsSentence("です。"))
    }

    @Test func worksWithoutSpaces() {
        var carry = SentenceCarry()
        let words = ["今日は", "晴れ", "です。", "明日", "は"].enumerated().map { TimedWord(text: $1, start: Double($0) * 2, end: Double($0) * 2 + 1) }
        let kept = carry.settle(Heard(text: "今日は晴れです。明日は", words: words), in: [Float](repeating: 0.1, count: 10 * Audio.sampleRate), isLast: false)
        #expect(kept.heard.text == "今日は晴れです。")
        #expect(carry.text == "明日は")
    }

    @Test func keepsEverythingWithoutTimes() {
        var carry = SentenceCarry()
        let samples = [Float](repeating: 0.1, count: 20 * Audio.sampleRate)
        #expect(carry.settle(Heard(text: "Hola. Qué tal"), in: samples, isLast: false).heard.text == "Hola. Qué tal")
        #expect(carry.audio.isEmpty)
    }

    @Test func keepsWhatWasHeardIfTheSecondTimeGivesNothing() {
        var carry = SentenceCarry()
        let first = heard("Ya lo he enviado. Quiero ver si es.")
        _ = carry.settle(first.heard, in: first.samples, isLast: false)
        #expect(carry.settle(Heard(text: ""), in: first.samples, isLast: true).heard.text == "Quiero ver si es.")
    }
}

@Suite struct StutterTests {
    /// macOS has the word tagger of some languages only once it is asked for, and a Mac that has
    /// just been set up, as GitHub's are, may have English alone.
    private static func tagger(for language: NLLanguage) async -> Bool {
        if NLTagger.availableTagSchemes(for: .word, language: language).contains(.lexicalClass) { return true }
        return (try? await NLTagger.requestAssets(for: language, tagScheme: .lexicalClass)) == .available
    }

    @Test(.enabled("no Spanish word tagger on this Mac") { await tagger(for: .spanish) }, arguments: [
        ("Me regaló un un vuelo en avión.", "Me regaló un vuelo en avión."),
        ("Dependemos un poco más de de de de lo que nos ofrece la empresa.", "Dependemos un poco más de lo que nos ofrece la empresa."),
        ("Simplemente que en en en su tarjeta aparezca.", "Simplemente que en su tarjeta aparezca."),
        ("Para no entrar en conflictos de de copyright.", "Para no entrar en conflictos de copyright."),
        ("Apenas se resuelva, se se van a liberar todas.", "Apenas se resuelva, se van a liberar todas."),
        ("El link que se debe compartir sí es el el de la web.", "El link que se debe compartir sí es el de la web."),
    ])
    func takesOutStumblesInSpanish(_ said: String, _ meant: String) { #expect(Stutter.remove(from: said) == meant) }

    @Test(.enabled("no English word tagger on this Mac") { await tagger(for: .english) })
    func takesOutStumblesInEnglish() {
        #expect(Stutter.remove(from: "We need to to send the the invoice today.") == "We need to send the invoice today.")
    }

    @Test(.enabled("no French word tagger on this Mac") { await tagger(for: .french) })
    func takesOutStumblesInFrench() {
        #expect(Stutter.remove(from: "Je pense que le le client a payé la facture.") == "Je pense que le client a payé la facture.")
    }

    @Test(arguments: [
        "Muy muy poca gente va a tenerlo instalado.", "No no, eso no es lo que quería.", "Sí sí, mándalo ya.", "Está casi casi listo.",
        "I think that that report is wrong.", "He had had enough of it.", "It's very very important.",
        "Vous vous êtes trompé de facture.", "Nous nous voyons demain matin.", "C'est très très bien.",
        "Der Mann, der der Frau hilft, ist nett.", "Escribe a a.a@example.com", "Va de de-facto a formal.", "",
    ])
    func leavesEmphasisAndGrammar(_ text: String) { #expect(Stutter.remove(from: text) == text) }
}
