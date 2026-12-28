import Foundation
import Testing
@testable import DictationCore

@Suite struct WordTaggersTests {
    private let spanish = "Mañana por la mañana tenemos que mandar la factura al cliente de Madrid."
    private let french = "Je pense que le client a déjà payé la facture de la semaine dernière."
    private let catalan = "Demà al matí hem d'enviar la factura al client i després anirem a dinar tots junts."

    @Test func theChosenLanguageIsTheOnlyOne() {
        #expect(WordTaggers.languages(chosen: "fr", preferred: ["es-ES", "en-GB"]) == ["fr"])
        #expect(WordTaggers.languages(chosen: "fr", preferred: ["es-ES"], heard: spanish) == ["fr"])
    }

    @Test func detectingItGoesByTheMacsLanguages() {
        #expect(WordTaggers.languages(chosen: nil, preferred: ["es-419", "EN_us", "pt-BR"]) == ["es", "en", "pt"])
        #expect(WordTaggers.languages(chosen: nil, preferred: []) == [])
    }

    /// A Mac in English whose user dictates in French.
    @Test func detectingItGoesByWhatWasDictatedToo() {
        #expect(WordTaggers.languages(chosen: nil, preferred: ["en-US"], heard: french) == ["en", "fr"])
        #expect(WordTaggers.languages(chosen: nil, preferred: ["en-US"], heard: "Oui, merci.") == ["en"])
        #expect(WordTaggers.languages(chosen: nil, preferred: ["en-US"], heard: "") == ["en"])
    }

    @Test func languagesMacOSHasNoTaggerForAreLeftOut() {
        #expect(WordTaggers.languages(chosen: "ca", preferred: ["es-ES"]) == [])
        #expect(WordTaggers.languages(chosen: nil, preferred: ["ca-ES", "ja-JP", "es-ES"], heard: catalan) == ["es"])
    }

    /// Stands in for macOS: it has some taggers, and answers when told to.
    private final class Mac {
        let lock = NSLock()
        var asked: [String] = [], lines: [String] = [], answers: [String: (String?) -> Void] = [:]

        func taggers(here: Set<String>, patience: TimeInterval = 60) -> WordTaggers {
            WordTaggers(isHere: here.contains, fetch: { language, answer in
                self.lock.withLock { self.asked.append(language); self.answers[language] = answer }
            }, patience: patience, log: { line in self.lock.withLock { self.lines.append(line) } })
        }
    }

    @Test func asksOnceForWhatIsMissing() {
        let mac = Mac(), taggers = mac.taggers(here: ["en"])
        taggers.bring(["en", "es"])
        taggers.bring(["en", "es"])
        taggers.flush()
        #expect(mac.asked == ["es"])
        mac.answers["es"]?(nil)
        taggers.bring(["es", "fr"])
        taggers.flush()
        #expect(mac.asked == ["es", "fr"])
        #expect(mac.lines.contains("word tagger: 'es' is here"))
    }

    @Test func saysNothingWhenAllAreHere() {
        let mac = Mac(), taggers = mac.taggers(here: ["en", "es"])
        taggers.bring(["en", "es"])
        taggers.flush()
        #expect(mac.asked.isEmpty && mac.lines.isEmpty)
    }

    @Test func aFailureIsWrittenDownAndNotTriedAgain() {
        let mac = Mac(), taggers = mac.taggers(here: [])
        taggers.bring(["es"])
        taggers.flush()
        mac.answers["es"]?("offline")
        taggers.bring(["es"])
        taggers.flush()
        #expect(mac.asked == ["es"])
        #expect(mac.lines.last?.contains("can't bring 'es'") == true && mac.lines.last?.contains("offline") == true)
    }

    @Test func noAnswerIsWrittenDownToo() async throws {
        let mac = Mac(), taggers = mac.taggers(here: [], patience: 0.05)
        taggers.bring(["es"])
        for _ in 0..<100 where mac.lock.withLock({ mac.lines.count < 2 }) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(mac.lock.withLock { mac.lines.last }?.contains("no answer about 'es'") == true)
    }
}
