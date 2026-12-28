import Testing
@testable import DictationCore

@Suite struct NameCheckTests {
    let check = NameCheck(vocabulary: ["Chargebee", "Acme Master"],
                          learned: [LearnedPair(heard: "Matías", meant: "Mathieu", heardIsReal: true),
                                    LearnedPair(heard: "Javespot", meant: "HubSpot"),
                                    LearnedPair(heard: "Laura", meant: "Lara", kind: .ignored)])

    /// Everything is a word but these.
    func isWord(_ word: String) -> Bool { !["Chatbee", "Javespot", "Rodmaster", "Habspot"].contains(word) }

    func fixed(_ text: String, second: String) -> String {
        check.settle(check.doubts(in: text, isWord: isWord), in: text, second: second)
    }

    @Test func listsEachNameOnceAndNoneTheUserRefused() {
        #expect(check.vocabulary == ["Chargebee", "Acme Master", "Mathieu", "HubSpot"])
        #expect(NameCheck(vocabulary: ["HubSpot"], learned: [LearnedPair(heard: "Javespot", meant: "HubSpot")]).vocabulary == ["HubSpot"])
    }

    @Test func fixesAWordThatIsNone() {
        #expect(fixed("Mira la factura en Chatbee, por favor.", second: "Mira la factura en Chargebee por favor.")
                == "Mira la factura en Chargebee, por favor.")
        #expect(fixed("Open Habspot now", second: "Open HubSpot now.") == "Open HubSpot now")
    }

    @Test func fixesWhatTheUserFixedBefore() {
        #expect(fixed("Se lo dije a Matías ayer.", second: "Se lo dije a Mathieu ayer.") == "Se lo dije a Mathieu ayer.")
    }

    @Test func leavesItWhenTheSecondEngineHearsNoName() {
        for text in ["Se lo dije a Matías ayer.", "Mira la factura en Chatbee."] {
            #expect(fixed(text, second: text) == text)
            #expect(fixed(text, second: "") == text)
        }
    }

    /// The second engine, told to expect the names, writes them over everyday words.
    @Test func leavesAnEverydayWordAlone() {
        let text = "Lo cargué ayer."
        #expect(check.doubts(in: text, isWord: isWord).isEmpty)
        #expect(fixed(text, second: "Lo Chargebee ayer.") == text)
    }

    /// The name has to be heard where the doubt is, not elsewhere in the sentence.
    @Test func looksInThatPlaceOnly() {
        let text = "Matías llamó y luego hablé con Pedro."
        #expect(fixed(text, second: "Matías llamó y luego hablé con Mathieu.") == text)
        #expect(fixed("Matías habló con Matías.", second: "Matías habló con Mathieu.") == "Matías habló con Mathieu.")
    }

    @Test func putsBackANameBrokenInTwoOrRunTogether() {
        #expect(fixed("Abre a Rodmaster y mira.", second: "Abre Acme Master y mira.").hasSuffix("Acme Master y mira."))
        let split = NameCheck(vocabulary: [], learned: [LearnedPair(heard: "charge bee", meant: "Chargebee")])
        let text = "In charge bee, please."
        #expect(split.settle(split.doubts(in: text, isWord: { _ in true }), in: text, second: "In Chargebee please") == "In Chargebee, please.")
    }

    @Test func asksNothingOfATextWithTheNamesRight() {
        #expect(check.doubts(in: "Mathieu usa HubSpot, chargebee y Acme Master.", isWord: isWord).isEmpty)
        #expect(check.doubts(in: "", isWord: isWord).isEmpty)
        #expect(NameCheck(vocabulary: [], learned: []).doubts(in: "Chatbee", isWord: isWord).isEmpty)
    }
}
