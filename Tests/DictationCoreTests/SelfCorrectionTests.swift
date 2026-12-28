import NaturalLanguage
import Testing
@testable import DictationCore

@Suite struct SelfCorrectionTests {
    /// A Mac that has just been set up may have the word tagger of English alone.
    private static func tagger(for language: NLLanguage) async -> Bool {
        if NLTagger.availableTagSchemes(for: .word, language: language).contains(.lexicalClass) { return true }
        return (try? await NLTagger.requestAssets(for: language, tagScheme: .lexicalClass)) == .available
    }

    @Test(.enabled("no Spanish word tagger on this Mac") { await tagger(for: .spanish) }, arguments: [
        ("El martes, no, mejor el jueves, nos vemos en la oficina.", "El jueves, nos vemos en la oficina."),
        ("Quedamos a las cinco, no, a las seis en la puerta.", "Quedamos a las seis en la puerta."),
        ("Respóndele por WhatsApp, perdón, por Outlook.", "Respóndele por Outlook."),
        ("Son 300 euros, digo, 350 euros más IVA.", "Son 350 euros más IVA."),
        ("Vamos en coche, bueno, mejor en tren, que es más rápido.", "Vamos en tren, que es más rápido."),
        ("Dame un porcentaje del tren. Perdón, del billete.", "Dame un porcentaje del billete."),
        ("Y es el que la Unión Europea, perdón, el que en general todos usan.", "Y es el que en general todos usan."),
        ("Quedamos a las cinco, no, a las seis, no, a las siete.", "Quedamos a las siete."),
    ])
    func leavesOutWhatWasTakenBack(_ said: String, _ meant: String) { #expect(SelfCorrection.apply(to: said) == meant) }

    @Test(.enabled("no English word tagger on this Mac") { await tagger(for: .english) }, arguments: [
        ("We meet on Monday, no wait, on Wednesday at ten.", "We meet on Wednesday at ten."),
        ("Move the call to three, sorry, to four thirty.", "Move the call to four thirty."),
    ])
    func inEnglish(_ said: String, _ meant: String) { #expect(SelfCorrection.apply(to: said) == meant) }

    @Test(arguments: [
        "No, mejor lo dejamos para otro día.", "El jueves no puedo, mejor el viernes.", "Prefiero el martes, no el jueves.",
        "El jueves no puedo, no, el viernes tampoco.", "Ha llegado el pedido de Marta, no el de Pablo.",
        "¿Te va bien a las cinco? No, a las seis no puedo.", "El problema, digo yo, es que nadie lo revisa.",
        "¿Lo ves, no, Ana?", "Han comprado estos bonos, no, no, no, inversión financiera no.", "Era un mal negocio. Digo, tía, qué morro.",
        "Hola, perdona, la puerta de atrás está abierta.", "I like the design, I mean, the colors are great.",
        "Sorry, the file is too big, I mean, really big.", "Bueno, no, no hace falta que vengas.", "",
    ])
    func leavesTheRestAlone(_ text: String) { #expect(SelfCorrection.apply(to: text) == text) }

    @Test func isAskedFor() {
        let said = "We meet on Monday, no, on Wednesday."
        #expect(TextCleaner().clean(said) == said)
    }
}
