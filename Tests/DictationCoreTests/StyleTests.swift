import Foundation
import Testing
@testable import DictationCore

/// The cases are rewrites Apple's on-device model and Qwen3.5 wrote for real dictations.
@Suite struct StyleCheckTests {
    @Test func dropsMadeUpSalutationsAndSignOffs() {
        let original = "Buenos días, le escribo para solicitar una reunión la semana que viene."
        #expect(StyleCheck.tidy("Estimado cliente, le escribo para solicitar una reunión la semana que viene.", original: original)
            == "Le escribo para solicitar una reunión la semana que viene.")
        #expect(StyleCheck.tidy("Distinguidos señores: le escribo para solicitar una reunión.\n\nAtentamente,\n\n—", original: original)
            == "Le escribo para solicitar una reunión.")
        #expect(StyleCheck.tidy("Le escribo para solicitar una reunión. Atentamente, Ana", original: original)
            == "Le escribo para solicitar una reunión.")
    }

    @Test func keepsTheNameASalutationIsAddressedTo() {
        let original = "Oye Marta, ¿me puedes mandar el contrato de Acme antes del viernes?"
        #expect(StyleCheck.tidy("Estimada Marta, ¿podría enviarme el contrato de Acme antes del viernes?", original: original)
            == "Marta, ¿podría enviarme el contrato de Acme antes del viernes?")
    }

    @Test func keepsSalutationsTheDictationHad() {
        let original = "Hola, te confirmo que mañana pasamos a por las bicis."
        #expect(StyleCheck.tidy("Hola, le confirmo que mañana pasaremos a recoger las bicicletas.", original: original)
            == "Hola, le confirmo que mañana pasaremos a recoger las bicicletas.")
        #expect(StyleCheck.tidy("«Te confirmo que mañana pasamos.»", original: original) == "Te confirmo que mañana pasamos.")
    }

    @Test func refusesRewritesThatLoseFiguresOrNames() {
        let original = "Hola, te confirmo que mañana a las 10:30 pasamos a recoger las 12 bicis por vuestra oficina de Barcelona."
        #expect(StyleCheck.problems(original: original, rewrite:
            "Le informo que mañana a las diez y media procederemos a la recogida de las doce bicicletas en su oficina de Barcelona.")
            == [.numbers])
        #expect(StyleCheck.problems(original: original, rewrite:
            "Le confirmo que mañana a las 10:30 recogeremos las 12 bicicletas en su oficina de Madrid.") == [.names])
        #expect(StyleCheck.problems(original: original, rewrite:
            "Hola, te confirmo que mañana a las 10:30 vamos a recoger las 12 bicis en vuestra oficina de Barcelona.").isEmpty)
    }

    @Test func refusesTranslationsSwearingAndPadding() {
        let original = "Oye Marta, ¿me puedes mandar el contrato de Acme antes del viernes? Que lo necesito para el comité."
        #expect(StyleCheck.problems(original: original, rewrite:
            "Hey Marta, can you send me the Acme contract before Friday? I need it for the committee.").contains(.language))
        #expect(StyleCheck.problems(original: "Al final no puedo ir a la cena del jueves. Lo siento mucho.",
                                    rewrite: "Al final no voy a poder ir a la cena del jueves. Lo siento, joder.") == [.swearing])
        let padded = String(repeating: "Le ruego encarecidamente que tenga a bien considerar esta solicitud. ", count: 4)
        #expect(StyleCheck.problems(original: "¿Me ayudas con el informe?", rewrite: padded).contains(.length))
        #expect(StyleCheck.problems(original: "Hola", rewrite: "  ") == [.empty])
    }

    @Test func seesWhenNothingChanged() {
        #expect(StyleCheck.isSame("Gracias por la presentación de ayer, me pareció muy interesante.",
                                  "Gracias por la presentación de ayer; me pareció muy interesante"))
        #expect(!StyleCheck.isSame("Te paso el enlace.", "Le envío el enlace."))
    }

    @Test func promptNamesTheStyleAndTheLanguage() {
        let prompt = Style.formal.prompt(for: "Te paso el enlace del documento, échale un ojo cuando puedas.")
        #expect(prompt.contains("Trata de usted"))
        #expect(prompt.contains("Idioma: español"))
        #expect(prompt.hasSuffix("Texto: Te paso el enlace del documento, échale un ojo cuando puedas."))
    }
}
