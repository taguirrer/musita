import Testing
@testable import DictationCore

@Suite struct ScreenNamesTests {
    /// A conversation, and another one beside it.
    let chat = """
    Hi Mathieu, hi Claire, the invoice shows the name as TADJO, with Norvic Services as the supplier. \
    Mathieu, can you check it?
    """
    let beside = "Matthieu llega el lunes. Escribe a Matthieu y a Matthieu otra vez."
    let learned = [LearnedPair(heard: "Matías", meant: "Matthieu", heardIsReal: true),
                   LearnedPair(heard: "Tajo", meant: "Tadjo", heardIsReal: true),
                   LearnedPair(heard: "Mathieu", meant: "Matthieu", heardIsReal: true)]

    func spell(_ text: String, _ places: [String], learned: [LearnedPair] = [], known: [String] = []) -> String {
        let ordinary: Set = ["vale", "valle", "tajo", "dile", "para", "sobre", "que", "habla", "con"]
        let none: Set = ["Matthieu", "Clairo", "Quander", "Flotify", "Norvik"]
        return ScreenNames(places).spell(text, learned: learned, known: known, isWord: { !none.contains($0) },
                                         isOrdinary: { ordinary.contains($0.lowercased()) }).text
    }

    @Test func spellsANameAsTheConversationDoes() {
        #expect(spell("Si Claire o Matthieu escribieron a Norvic ayer.", [chat, beside])
                == "Si Claire o Mathieu escribieron a Norvic ayer.")
        #expect(spell("Dile a Mathieu que sí", [beside, chat]) == "Dile a Matthieu que sí")
    }

    @Test func theConversationBeatsWhatTheUserTaught() {
        #expect(spell("Dile a Mathieu que sí", [chat], learned: learned) == "Dile a Mathieu que sí")
        #expect(spell("Dile a Matías que sí", [chat], learned: learned) == "Dile a Mathieu que sí")
    }

    @Test func aRealNameOnceCorrectedNeedsTheNameInTheConversation() {
        let talk = String(repeating: "vamos a otra cosa. ", count: 40)
        #expect(spell("Dile a Matías que sí", ["Enviar", talk, chat], learned: learned) == "Dile a Matías que sí")
        #expect(spell("Dile a Matías que sí", ["Enviar", talk + chat, beside], learned: learned) == "Dile a Mathieu que sí")
    }

    @Test func anEarlierMistakeInTheConversationDoesNotWin() {
        #expect(spell("Dile a Matthieu", [chat + " Dile a Matthieu que vale."]) == "Dile a Mathieu")
        #expect(spell("Dile a Matthieu", ["Mathieu", beside]) == "Dile a Mathieu")
    }

    @Test func leavesARealNameThatOnlyResemblesAnother() {
        #expect(spell("Habla con Carla", ["Factura de Carlos Soler"]) == "Habla con Carla")
        #expect(spell("Dile a Matías que sí", [chat]) == "Dile a Matías que sí")
        #expect(spell("Habla con Jan", ["Chan te espera"]) == "Habla con Jan")
    }

    @Test func fixesAWordThatIsNone() {
        #expect(spell("Habla con Quander", ["Reunión con Quandor"]) == "Habla con Quandor")
        #expect(spell("Habla con Flotify", ["Flotifya"], known: ["Flotify"]) == "Habla con Flotify")
    }

    @Test func writesAShoutedNameAsAName() {
        #expect(spell("No nos mareemos con Tajo, Norvic", [chat], learned: learned) == "No nos mareemos con Tadjo, Norvic")
        #expect(spell("Habla con Norvik", ["NORVIC"]) == "Habla con Norvic")
    }

    @Test func leavesEverydayWordsAccentsAndAddresses() {
        #expect(spell("Vale, para Valle", ["Valle", "Vale"]) == "Vale, para Valle")
        #expect(spell("Dile a José", ["Jose"]) == "Dile a José")
        #expect(spell("Escribe a Matthieu@acme.com", [chat]) == "Escribe a Matthieu@acme.com")
        #expect(spell("Dile a Matthieu", []) == "Dile a Matthieu")
        #expect(spell("Dile a Matthieuuuu", [chat]) == "Dile a Matthieuuuu")
    }
}
