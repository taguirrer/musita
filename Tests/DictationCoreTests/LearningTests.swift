import Foundation
import Testing
@testable import DictationCore

@Suite struct SoundAlikeTests {
    @Test func tellsMishearingsFromChangesOfMind() {
        let misheard = [("Matías", "Mathieu"), ("Javespot", "HubSpot"), ("charge bee", "Chargebee"), ("Tanoz", "Tanot"),
                        ("nasa", "NASA"), ("Cuber Netis", "Kubernetes"), ("Shargebi", "Chargebee")]
        let reworded = [("lunes", "martes"), ("Laura", "Marta"), ("cuatro", "cinco"), ("reunión", "llamada"), ("bien", "mal")]
        for (heard, meant) in misheard { #expect(SoundAlike.similarity(heard, meant) >= 0.5, "\(heard) / \(meant)") }
        for (before, after) in reworded { #expect(SoundAlike.similarity(before, after) < 0.5, "\(before) / \(after)") }
    }
}

@Suite struct EditDiffTests {
    @Test func findsAWordFixedByHand() {
        #expect(EditDiff.corrections(pasted: "Le dije a Matías que venga mañana. ",
                                     edited: "Le dije a Mathieu que venga mañana.")
            == [Mishearing(heard: "Matías", meant: "Mathieu")])
    }

    @Test func ignoresTheRestOfTheField() {
        let field = "Hola equipo,\n\nOs escribo por lo de ayer. Lo subimos a HubSpot esta tarde y lo vemos. Un saludo"
        #expect(EditDiff.corrections(pasted: "Lo subimos a Javespot esta tarde y lo vemos.", edited: field)
            == [Mishearing(heard: "Javespot", meant: "HubSpot")])
    }

    @Test func joinsAndSplitsWords() {
        #expect(EditDiff.corrections(pasted: "The invoice is in charge bee already", edited: "The invoice is in Chargebee already")
            == [Mishearing(heard: "charge bee", meant: "Chargebee")])
    }

    @Test func findsFixesAtEitherEnd() {
        #expect(EditDiff.corrections(pasted: "Matías, te llamo luego", edited: "Antes de nada. Mathieu, te llamo luego")
            == [Mishearing(heard: "Matías", meant: "Mathieu")])
        #expect(EditDiff.corrections(pasted: "Esto lo lleva Matías", edited: "Esto lo lleva Mathieu y nadie más")
            == [Mishearing(heard: "Matías", meant: "Mathieu")])
    }

    @Test func leavesRewordingsAlone() {
        #expect(EditDiff.corrections(pasted: "Nos vemos el lunes en la oficina", edited: "Nos vemos el martes en la oficina").isEmpty)
        #expect(EditDiff.corrections(pasted: "Gracias por el informe", edited: "Muchas gracias por el informe de ayer").isEmpty)
        #expect(EditDiff.corrections(pasted: "hola, qué tal todo", edited: "Hola, qué tal todo").isEmpty)
    }

    @Test func keepsBrandCapitals() {
        #expect(EditDiff.corrections(pasted: "Estudié en nasa dos años", edited: "Estudié en NASA dos años")
            == [Mishearing(heard: "nasa", meant: "NASA")])
    }

    @Test func takesANameThatSoundsOnlyRoughlyAlike() {
        let pasted = "Ahora voy a decir Chatspeak y luego lo voy a corregir."
        let sent = "Este prompt lo he dictado. Ahora voy a decir Chargebee y luego lo voy a corregir."
        let fix = Mishearing(heard: "Chatspeak", meant: "Chargebee")
        let known = EditDiff.edits(pasted: pasted, edited: sent, isMisheardName: { $0 == fix })
        #expect(known.corrections == [fix] && !known.unexplained)
        // Not a name as far as anyone knows: not learned, and not taken for a correct text either.
        #expect(EditDiff.edits(pasted: pasted, edited: sent) == .init(corrections: [], unexplained: true))
        // Too far apart, or not the only change: no name is taken on trust.
        #expect(EditDiff.edits(pasted: "Lo tengo en Slack desde ayer", edited: "Lo tengo en Teams desde ayer",
                               isMisheardName: { _ in true }) == .init(corrections: [], unexplained: true))
        #expect(EditDiff.edits(pasted: pasted, edited: "Ahora voy a decir Chargebee y después lo voy a corregir.",
                               isMisheardName: { _ in true }) == .init(corrections: [], unexplained: true))
        // At the end, only if nothing else follows.
        #expect(EditDiff.edits(pasted: "Lo pago con Chatspeak", edited: "Lo pago con Chargebee",
                               isMisheardName: { _ in true }).corrections == [fix])
        #expect(EditDiff.edits(pasted: "Lo pago con Chatspeak", edited: "Lo pago con Chargebee y ya está",
                               isMisheardName: { _ in true }) == .init(corrections: [], unexplained: true))
    }

    @Test func tellsWhenWhatWasSaidIsInDoubt() {
        func unexplained(_ pasted: String, _ edited: String) -> Bool { EditDiff.edits(pasted: pasted, edited: edited).unexplained }
        #expect(unexplained("Nos vemos el lunes en la oficina", "Nos vemos el martes en la oficina"))
        #expect(unexplained("Nos vemos en la oficina el lunes", "Nos vemos en la oficina el martes"))
        // Untouched, fixed, capitalised, cut or added to: the words said are still known.
        #expect(!unexplained("Nos vemos el lunes en la oficina", "Hola. Nos vemos el lunes en la oficina. Gracias"))
        #expect(!unexplained("Le dije a Matías que venga", "Le dije a Mathieu que venga"))
        #expect(!unexplained("hola, qué tal todo", "Hola, qué tal todo"))
        #expect(!unexplained("Pues nos vemos el lunes en la oficina", "Nos vemos el lunes en la oficina"))
    }

    @Test func aDrawnOutWordIsNotACorrection() {
        for meant in ["siiiii", "Siiii", "SIIII", "sííí"] {
            #expect(EditDiff.edits(pasted: "Si se está aprendiendo algo", edited: "\(meant) se está aprendiendo algo")
                == .init(corrections: [], unexplained: false), "\(meant)")
        }
        // Not the word heard: nothing to learn, and what was said is in doubt.
        #expect(EditDiff.edits(pasted: "Le dije a Matías que venga", edited: "Le dije a Mathieuuu que venga")
            == .init(corrections: [], unexplained: true))
        // Names with the same letter twice, or three times in capitals, still count.
        #expect(EditDiff.corrections(pasted: "Le dije a Mateo que venga", edited: "Le dije a Matteo que venga")
            == [Mishearing(heard: "Mateo", meant: "Matteo")])
        #expect(!EditDiff.isStretched(Mishearing(heard: "I triple E", meant: "IEEE")))
        #expect(EditDiff.edits(pasted: "Está muy bien todo esto", edited: "Está muy bieeeen todo esto") == .init())
    }

    @Test func givesUpWhenTheDictationIsGone() {
        #expect(EditDiff.corrections(pasted: "Le dije a Matías que venga mañana", edited: "").isEmpty)
        #expect(EditDiff.corrections(pasted: "Le dije a Matías que venga mañana", edited: "Otra cosa que no tiene nada que ver a Mathieu").isEmpty)
        #expect(!EditDiff.holds(pasted: "Mathieu", edited: "Mathieu"))  // one word has nothing to anchor it
    }
}

@Suite struct LearnedStoreTests {
    /// Stands in for the spelling checker: these are "in the dictionary".
    let known: Set<String> = ["Matías", "Mathieu", "charge", "bee", "cuenta", "cuentas", "esta", "está"]
    var isWord: (String) -> Bool { { known.contains($0) } }
    var isOrdinary: (String) -> Bool { { ["cuenta", "cuentas", "esta", "está", "charge", "bee"].contains($0.lowercased()) } }

    private func record(_ store: LearnedStore, _ heard: String, _ meant: String, _ recordings: [UUID] = []) -> LearnedStore.Outcome {
        store.record(Mishearing(heard: heard, meant: meant), recordings: recordings, isWord: isWord, isOrdinary: isOrdinary)
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("musita-learned-\(UUID().uuidString).json")
    }

    @Test func aFixIsNotedWithItsRecordings() {
        let store = LearnedStore(url: nil)
        let first = UUID(), second = UUID()
        #expect(record(store, "Javespot", "HubSpot", [first]) == .noted(store.pairs[0]))
        _ = record(store, "javespot", "HubSpot", [first, second])
        _ = record(store, "Javespot", "HubSpot")  // the voice wasn't being kept
        #expect(store.pairs.count == 1)
        #expect(store.pairs[0].sightings == 3)
        #expect(store.pairs[0].recordings == [first, second])
    }

    @Test func tellsWhetherWhatWasHeardCanBeRight() {
        let store = LearnedStore(url: nil)
        for (heard, meant) in [("Javespot", "HubSpot"), ("charge bee", "Chargebee"), ("Matías", "Mathieu")] {
            _ = record(store, heard, meant)
        }
        #expect(store.pairs.map(\.heard) == ["Matías", "charge bee", "Javespot"])
        #expect(store.pairs.map(\.heardIsReal) == [true, false, false])
    }

    @Test func sayingNoPutsEverythingBack() {
        let store = LearnedStore(url: nil)
        _ = record(store, "Matías", "Mathieu", [UUID()])
        let before = store.pairs
        _ = record(store, "Matías", "Mathieu", [UUID()])
        _ = record(store, "Javespot", "HubSpot")
        #expect(store.pairs != before)
        store.restore(before)
        #expect(store.pairs == before)
    }

    @Test func ordinaryWordsAreNotLearned() {
        let store = LearnedStore(url: nil)
        #expect(record(store, "cuenta", "cuentas") == .nothing)
        #expect(record(store, "Esta", "Está") == .nothing)
        #expect(store.pairs.isEmpty)
    }

    @Test func whatWasIgnoredStaysIgnored() {
        let store = LearnedStore(url: nil)
        _ = record(store, "Matías", "Mathieu")
        store.ignore(id: store.pairs[0].id)
        #expect(record(store, "Matías", "Mathieu", [UUID()]) == .ignored)
        #expect(store.pairs.count == 1 && store.pairs[0].recordings.isEmpty)
    }

    @Test func survivesARestart() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LearnedStore(url: url)
        _ = record(store, "Matías", "Mathieu", [UUID()])
        #expect(LearnedStore(url: url).pairs == store.pairs)
        let permissions = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test func pairsOfEarlierVersionsBecomeNotes() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        func old(_ heard: String, _ meant: String, _ kind: String) -> String {
            """
            {"id":"\(UUID().uuidString)","heard":"\(heard)","meant":"\(meant)","kind":"\(kind)","sightings":2,
             "lastSeen":787654321,"meantWhere":["Mail · Mathieu Dupont"],"heardWhere":[]}
            """
        }
        let file = [old("Matías", "Mathieu", "contested"), old("Javespot", "HubSpot", "pending"), old("Laura", "Lara", "ignored")]
        try Data("[\(file.joined(separator: ","))]".utf8).write(to: url)
        let pairs = LearnedStore(url: url).pairs
        #expect(pairs.map(\.meant) == ["Mathieu", "HubSpot", "Lara"])
        #expect(pairs.map(\.kind) == [.noted, .noted, .ignored])
        #expect(pairs.prefix(2).map(\.heardIsReal) == [true, false])
        #expect(pairs.allSatisfy { $0.sightings == 2 && $0.recordings.isEmpty })
    }

    @Test func drawnOutWordsOfEarlierVersionsAreForgotten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musita-learned-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = [LearnedPair(heard: "Si", meant: "siiiii"), LearnedPair(heard: "Matías", meant: "Matthieu")]
        try JSONEncoder().encode(old).write(to: url)
        #expect(LearnedStore(url: url).pairs.map(\.meant) == ["Matthieu"])
        // Out of the file too, which training reads.
        let saved = try JSONDecoder().decode([LearnedPair].self, from: Data(contentsOf: url))
        #expect(saved.map(\.meant) == ["Matthieu"])
    }

    @Test func anEverydayWordTypedWithoutItsAccentIsNotLearned() {
        let store = LearnedStore(url: nil)
        let ordinary: (String) -> Bool = { ["sesión", "sección"].contains($0.lowercased()) }
        let guesses: (String) -> [String] = { $0 == "sesion" ? ["sesión", "lesión", "cesión"] : [] }
        let typo = Mishearing(heard: "sección", meant: "sesion")
        #expect(store.record(typo, isWord: { _ in true }, isOrdinary: ordinary, guesses: guesses) == .nothing)
        // A name that only looks like an everyday word is still learned.
        let name = Mishearing(heard: "Valentina", meant: "Valentyna")
        #expect(store.record(name, isWord: { $0 == "Valentina" }, isOrdinary: ordinary, guesses: { _ in ["Valentina"] }) != .nothing)
    }

    @Test func blanksTheWordInItsSentence() {
        let text = "Primera frase. Hola Matías, te mando el contrato. Y otra más."
        let range = text.range(of: "Matías")!
        #expect(text.sentence(blanking: range) == "Hola ___, te mando el contrato.")
    }
}

@Suite struct EditPlaceTests {
    private let pasted = "Hablé con Matías, y luego vi los datos en Javespot. Llamo a Matías (o a su jefe) por la tarde."
    private let mathieu = Mishearing(heard: "Matías", meant: "Mathieu")

    @Test func putsEveryFixWhereItWasMade() {
        let sent = "Hablé con Mathieu, y luego vi los datos en HubSpot. Llamo a Mathieu (o a su jefe) por la tarde."
        let edits = EditDiff.edits(pasted: pasted, edited: sent)
        #expect(edits.corrections == [mathieu, Mishearing(heard: "Javespot", meant: "HubSpot")])
        #expect(edits.corrected == sent)
    }

    @Test func leavesTheSameWordAloneWhereItWasRight() {
        let sent = pasted.replacingOccurrences(of: "a Matías", with: "a Mathieu")
        let edits = EditDiff.edits(pasted: pasted, edited: sent)
        #expect(edits.corrections == [mathieu])
        #expect(edits.corrected == sent)
    }

    @Test func keepsOnlyTheDictationAndItsFixes() {
        // Other text around, a word added and a name of several words, at both ends.
        #expect(EditDiff.edits(pasted: "¿Matías mira luego todo lo de charge bee?",
                               edited: "Hola. ¿Mathieu mira luego hoy todo lo de Chargebee? Gracias").corrected
            == "¿Mathieu mira luego todo lo de Chargebee?")
        #expect(EditDiff.edits(pasted: pasted, edited: pasted + " Un saludo").corrected == nil)
    }
}

@Suite struct EditWatchTests {
    @Test func learnsFromEveryDictationInTheMessage() {
        var watch = EditWatch()
        _ = watch.add(.init(pasted: "Le dije a Matías que venga mañana."))
        var holds = watch.observe("Le dije a Matías que venga mañana. ")
        #expect(holds)
        _ = watch.add(.init(pasted: "Lo subimos a Javespot esta tarde."))
        watch.observe("Le dije a Matías que venga mañana. Lo subimos a Javespot esta tarde. ")
        // Both fixed at the end, just before sending.
        holds = watch.observe("Le dije a Mathieu que venga mañana. Lo subimos a HubSpot esta tarde.")
        #expect(holds)
        holds = watch.observe("")  // sent: the field is empty again
        #expect(!holds)
        #expect(EditWatch.findings(in: watch.dictations).map(\.fix)
            == [Mishearing(heard: "Matías", meant: "Mathieu"), Mishearing(heard: "Javespot", meant: "HubSpot")])
    }

    @Test func gathersTheRecordingsOfEachFix() {
        let first = UUID(), second = UUID(), doubtful = UUID()
        var watch = EditWatch()
        _ = watch.add(.init(id: first, pasted: "Le dije a Matías que venga mañana."))
        _ = watch.add(.init(id: second, pasted: "Luego llamo a Matías desde casa."))
        _ = watch.add(.init(id: doubtful, pasted: "El lunes ceno con Matías en la playa."))
        watch.observe("Le dije a Mathieu que venga mañana. Luego llamo a Mathieu desde casa. El martes ceno con Mathieu en la playa.")
        let findings = EditWatch.findings(in: watch.dictations)
        #expect(findings.map(\.fix) == [Mishearing(heard: "Matías", meant: "Mathieu")])
        #expect(findings.first?.recordings == [first, second])
    }

    @Test func whatTheEngineHeardRightTeachesNothing() {
        var watch = EditWatch()
        // A name on screen, or the dictionary, changed it; the user put it back.
        _ = watch.add(.init(pasted: "Hola Mathieu, te mando el contrato luego", heard: "hola Matías, te mando el contrato luego"))
        watch.observe("Hola Matías, te mando el contrato luego")
        #expect(watch.dictations[0].edits.corrections == [Mishearing(heard: "Mathieu", meant: "Matías")])
        #expect(EditWatch.findings(in: watch.dictations).isEmpty)
    }

    @Test func aWordCaughtHalfDeletedIsNotAFix() {
        func edits(_ pasted: String, _ readings: [String], returnAfter: Int? = nil) -> EditDiff.Edits {
            var watch = EditWatch()
            _ = watch.add(.init(pasted: pasted))
            for (index, reading) in readings.enumerated() {
                watch.observe(reading)
                if index == returnAfter { watch.returnPressed() }
            }
            return watch.dictations[0].edits
        }
        let doubtful = EditDiff.Edits(corrections: [], unexplained: true)
        let pasted = "Hablamos con Tanota", cut = "Hablamos con Tanot"
        let fixed = EditDiff.Edits(corrections: [Mishearing(heard: "Tanota", meant: "Tanot")], corrected: cut)
        // Deleted, whether or not something else was written, or from the front.
        #expect(edits(pasted, [pasted, cut, "Mejor otro día"]) == doubtful)
        #expect(edits(pasted, [pasted, cut, ""]) == doubtful)
        #expect(edits("Matías, te llamo luego", ["tías, te llamo luego", "luego"]) == doubtful)
        // A Return that only started a new line before deleting isn't sending.
        #expect(edits(pasted, [pasted, pasted + "\n", cut, ""], returnAfter: 0) == doubtful)
        // Sent with Return, or left in the field: the user meant it.
        #expect(edits(pasted, [pasted, cut, ""], returnAfter: 1) == fixed)
        #expect(edits(pasted, [pasted, cut]) == fixed)
        // Any other fix counts however the text left the field.
        #expect(edits("Hablamos con Matías", ["Hablamos con Mathieu", ""]).corrections
            == [Mishearing(heard: "Matías", meant: "Mathieu")])
    }

    @Test func letsTheOldestGoPastTheLimit() {
        var watch = EditWatch()
        for index in 0..<EditWatch.most {
            let dropped = watch.add(.init(pasted: "dictado número \(index)"))
            #expect(dropped == nil)
        }
        let dropped = watch.add(.init(pasted: "uno más"))
        #expect(dropped?.pasted == "dictado número 0")
        #expect(watch.dictations.count == EditWatch.most)
    }
}
