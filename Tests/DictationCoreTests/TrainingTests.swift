import Foundation
import Testing
@testable import DictationCore

@Suite struct SampleBlocksTests {
    private struct Head: Codable, Equatable { var modelPath: String; var adapter: String? }

    /// Gives `data` back in small pieces, as a pipe does.
    private func reader(_ data: Data, piece: Int = 7) -> SampleBlocks.Reader {
        var rest = data
        return SampleBlocks.Reader { count in
            let next = rest.prefix(min(count, piece))
            rest = rest.dropFirst(next.count)
            return Data(next)
        }
    }

    @Test func readsBackWhatWasWritten() throws {
        var data = try SampleBlocks.block(Head(modelPath: "/a b/ñ", adapter: nil))
        data += try SampleBlocks.dictation("Hola, Chargebee", language: nil, audio: [0, 0.5, -1, 2])
        let blocks = reader(data)
        #expect(try blocks.head(Head.self) == Head(modelPath: "/a b/ñ", adapter: nil))
        let dictation = try #require(try blocks.head(SampleBlocks.Dictation.self))
        #expect(dictation == SampleBlocks.Dictation(text: "Hola, Chargebee", language: nil, samples: 4))
        for (a, b) in zip(try blocks.audio(4), [0, 0.5, -1, 1] as [Float]) { #expect(abs(a - b) < 0.0001) }
        #expect(try blocks.head(SampleBlocks.Dictation.self) == nil)
    }

    /// The names `train.py` reads.
    @Test func jsonIsAsPythonExpects() throws {
        let data = try SampleBlocks.block(Head(modelPath: "x", adapter: "y"))
        #expect(Int(data[0]) == data.count - 4)
        let json = try #require(try JSONSerialization.jsonObject(with: data.dropFirst(4)) as? [String: String])
        #expect(json == ["model_path": "x", "adapter": "y"])
    }

    @Test func cutShort() throws {
        let data = try SampleBlocks.dictation("Hola", language: "es", audio: [0, 0, 0])
        #expect(throws: (any Error).self) { try reader(data.prefix(10)).head(SampleBlocks.Dictation.self) }
        let blocks = reader(data.dropLast(1))
        _ = try blocks.head(SampleBlocks.Dictation.self)
        #expect(throws: (any Error).self) { try blocks.audio(3) }
    }
}

@Suite struct TeachableEngineTests {
    @Test func isToldByItsModelFile() {
        #expect(TeachableEngine(modelFile: "cohere-transcribe-2.0-Q8_0.gguf") == .cohere)
        #expect(TeachableEngine(modelFile: "ggml-large-v3-turbo.bin") == .whisper)
        for other in ["ggml-large-v3.bin", "ggml-base.bin", "ggml-large-v3-turbo-q5_0.bin", "canary-1b-v2-Q8_0.gguf"] {
            #expect(TeachableEngine(modelFile: other) == nil, "\(other)")
        }
    }

    /// The names `train.py` and `prepare.py` know.
    @Test func isNamedAsPythonExpects() {
        #expect(TeachableEngine.allCases.map(\.rawValue) == ["cohere", "whisper"])
    }
}

@Suite struct TrainingSetTests {
    private let both = TeachableEngine.cohere.languages

    /// An id that is for the exam, or that isn't.
    private func id(exam: Bool) -> UUID {
        while true {
            let id = UUID()
            if TrainingSet.isForExam(id) == exam { return id }
        }
    }

    private func candidate(_ text: String, seconds: Double = 5, exam: Bool = false, language: String? = "es",
                           _ change: (inout VoiceSample) -> Void = { _ in }) -> TrainingSet.Candidate {
        var sample = VoiceSample(engine: "Cohere", language: language, heard: text, pasted: text,
                                 audio: [Float](repeating: 0, count: Int(seconds * 16_000)))
        sample.id = id(exam: exam)
        change(&sample)
        return TrainingSet.Candidate(sample)
    }

    @Test func aFifthIsKeptForTheExamAndAlwaysTheSame() {
        let ids = (0..<5000).map { _ in UUID() }
        let share = Double(ids.filter(TrainingSet.isForExam).count) / 5000
        #expect(abs(share - 0.2) < 0.03)
        #expect(ids.map(TrainingSet.isForExam) == ids.map(TrainingSet.isForExam))
        let set = TrainingSet([candidate("para estudiar", exam: false), candidate("para el examen", exam: true)], languages: both, notes: [])
        #expect(set.study.map(\.text) == ["para estudiar"])
        #expect(set.exam.map(\.text) == ["para el examen"])
    }

    @Test func leavesOutWhatIsntToBeLearned() {
        let set = TrainingSet([
            candidate("dudoso") { $0.doubtful = true },
            candidate("no sé, siiiii"),
            candidate("demasiado largo", seconds: 31),
            candidate("muy corto", seconds: 0.2),
            candidate("bonjour à tous", language: "fr"),
            candidate("bon dia a tothom", language: "ca"),
            candidate("¿…?"),
            candidate("la sesion de hoy") { $0.fixes = [Mishearing(heard: "sección", meant: "sesion")] },
            candidate("este sí"),
        ], languages: both, notes: [], misspelt: { $0.filter { $0 == "sesion" } })
        #expect(set.study.map(\.text) == ["este sí"])
        #expect(abs(set.studySeconds - 5) < 0.01)
    }

    /// They teach nothing, but whether they are heard well still counts.
    @Test func longOnesAreExamined() {
        #expect(TrainingSet([candidate("largo", seconds: 40, exam: true)], languages: both, notes: []).exam.count == 1)
    }

    @Test func detectsTheLanguageWhenItWasLeftToTheEngine() {
        let set = TrainingSet([
            candidate("Je voudrais savoir si vous avez reçu la facture du mois dernier", language: nil),
            candidate("Quería saber si habéis recibido la factura del mes pasado", language: nil),
            candidate("I would like to know whether you got last month's invoice", language: nil),
        ], languages: both, notes: [])
        #expect(set.study.count == 2)
        #expect(set.study.map(\.language) == [nil, nil])
    }

    @Test func catalanIsForWhisperOnly() {
        let dictations = [candidate("bon dia a tothom", language: "ca"), candidate("buenos días a todos", language: "es"),
                          candidate("Voldria saber si heu rebut la factura del mes passat, que encara no m'ha arribat", language: nil)]
        #expect(TrainingSet(dictations, languages: TeachableEngine.cohere.languages, notes: []).study.map(\.language) == ["es"])
        #expect(TrainingSet(dictations, languages: TeachableEngine.whisper.languages, notes: []).study.count == 3)
    }

    @Test func putsRightTheWordsNoted() {
        var ignored = LearnedPair(heard: "hola", meant: "Lola")
        ignored.kind = .ignored
        let notes = [LearnedPair(heard: "Javespot", meant: "HubSpot"), LearnedPair(heard: "Matías", meant: "Mathieu", heardIsReal: true), ignored]
        let set = TrainingSet([candidate("hola, abre javespot\ny llama a Matías. Javespots no")], languages: both, notes: notes)
        #expect(set.study.map(\.text) == ["hola, abre HubSpot y llama a Matías. Javespots no"])
        #expect(set.names == ["HubSpot", "Mathieu"])
    }

    @Test func namesAreTheNotedAndTheFixedOnce() {
        let set = TrainingSet([candidate("con Chargebee") { $0.fixes = [Mishearing(heard: "charge bee", meant: "Chargebee")] },
                               candidate("con chargebee") { $0.fixes = [Mishearing(heard: "Charge B", meant: "chargebee")] }],
                              languages: both, notes: [LearnedPair(heard: "Javespot", meant: "HubSpot")])
        #expect(set.names == ["HubSpot", "Chargebee"])
    }

    /// Hearing "cuentas" where it wasn't said is a mistake like any other, not a name made up.
    @Test func anEverydayWordFixedIsNoName() {
        let set = TrainingSet([candidate("las cuentas") { $0.fixes = [Mishearing(heard: "cuenta", meant: "cuentas")] },
                               candidate("en Punta Alta") { $0.fixes = [Mishearing(heard: "puntal", meant: "Punta Alta")] }],
                              languages: both, notes: [], everyday: { $0.filter { ["cuentas", "Punta"].contains($0) } })
        #expect(set.names == ["Punta Alta"])
        #expect(set.study.count == 2)
    }

    @Test func keepsTheNewest() {
        let old = candidate("la primera") { $0.date = Date(timeIntervalSinceNow: -9000) }
        let set = TrainingSet((0..<TrainingSet.mostToStudy).map { candidate("dictado \($0)") } + [old], languages: both, notes: [])
        #expect(set.study.count == TrainingSet.mostToStudy)
        #expect(!set.study.contains { $0.text == "la primera" })
    }
}

@Suite struct ExamTests {
    @Test func countsWordsAndNames() {
        let names = [["chargebee"], ["punta", "alta"]]
        let score = Exam.Score(reference: "Abre Chargebee, y ve a Punta Alta.", heard: "abre charge bee y ve a punta alta", names: names)
        #expect(score == Exam.Score(words: 7, errors: 2, said: 2, found: 1, invented: 0))
        let made = Exam.Score(reference: "abre la puerta", heard: "abre la Chargebee", names: names)
        #expect(made == Exam.Score(words: 3, errors: 1, said: 0, found: 0, invented: 1))
        #expect(Exam.Score(reference: "hola a todos", heard: "") == Exam.Score(words: 3, errors: 3))
    }

    @Test func accentsCountAndPunctuationDoesnt() {
        #expect(Exam.Score(reference: "¿Qué tal?", heard: "que tal").errors == 1)
        #expect(Exam.Score(reference: "¿Qué tal?", heard: "qué, TAL").errors == 0)
        // The apostrophe too, and in Catalan it joins two words.
        #expect(Exam.words("Don’t") == ["don't"])
        #expect(Exam.words("L’home d'Anna, m'ha dit") == ["l'", "home", "d'", "anna", "m'", "ha", "dit"])
        #expect(Exam.words("d' l' x") == ["d'", "l'", "x"])
        // The same letter, written in two ways.
        #expect(Exam.words("cafe\u{301}") == Exam.words("café"))
    }

    private func marks(errors: Int = 50, found: Int = 10, invented: Int = 0, es: Int = 60, en: Int = 90) -> Exam.Marks {
        Exam.Marks(own: Exam.Score(words: 1000, errors: errors, said: 40, found: found, invented: invented),
                   general: ["es": Exam.Score(words: 3000, errors: es), "en": Exam.Score(words: 3000, errors: en)])
    }

    @Test func better() {
        #expect(Exam.verdict(trained: marks(errors: 30, found: 30), current: marks(), original: marks()) == .better)
        #expect(Exam.verdict(trained: marks(found: 11, es: 75), current: marks(), original: marks()) == .better, "0.5 points more is allowed")
    }

    @Test func noBetter() {
        #expect(Exam.verdict(trained: marks(), current: marks(), original: marks()) == .fewerNames)
        #expect(Exam.verdict(trained: marks(errors: 20), current: marks(), original: marks()) == .fewerNames)
        #expect(Exam.verdict(trained: marks(errors: 51, found: 30), current: marks(), original: marks()) == .worseWithTheUser)
        #expect(Exam.verdict(trained: marks(errors: 30, found: 30, es: 76), current: marks(), original: marks()) == .worseInGeneral("es"))
    }

    /// The first real training: 4 more names right and 1 where the text had another word.
    @Test func madeUpNamesAreMadeUpFor() {
        #expect(Exam.verdict(trained: marks(errors: 47, found: 14, invented: 1), current: marks(), original: marks()) == .better)
        #expect(Exam.verdict(trained: marks(errors: 47, found: 14, invented: 4), current: marks(), original: marks()) == .fewerNames)
        #expect(Exam.verdict(trained: marks(errors: 47, found: 14, invented: 3), current: marks(found: 12, invented: 1), original: marks()) == .fewerNames,
                "what the one in use makes up counts too")
        #expect(Exam.verdict(trained: marks(errors: 47, found: 9), current: marks(invented: 3), original: marks()) == .fewerNames,
                "fewer made up doesn't make up for one lost")
        #expect(Exam.verdict(trained: marks(errors: 47, found: 40, invented: 1), current: marks(found: 40), original: marks()) == .fewerNames)
    }

    /// A little lost each night would never show against the model in use.
    @Test func generalSpeechIsHeldAgainstTheOriginal() {
        #expect(Exam.verdict(trained: marks(errors: 30, found: 30, en: 110), current: marks(en: 105), original: marks()) == .worseInGeneral("en"))
    }

    @Test func withEveryNameRightFewerMistakesWillDo() {
        #expect(Exam.verdict(trained: marks(errors: 49, found: 40), current: marks(found: 40), original: marks()) == .better)
        #expect(Exam.verdict(trained: marks(found: 40), current: marks(found: 40), original: marks()) == .fewerNames)
    }

    @Test func nothingToExamine() {
        #expect(Exam.verdict(trained: marks(), current: Exam.Marks(), original: marks()) == .nothingToExamine)
        var cut = marks(errors: 0, found: 40)
        cut.general["en"] = nil
        #expect(Exam.verdict(trained: cut, current: marks(), original: marks()) == .nothingToExamine)
    }
}

@Suite struct TrainingNightTests {
    private func quiet(_ change: (inout TrainingConditions) -> Void = { _ in }) -> TrainingConditions {
        var now = TrainingConditions()
        now.idle = 601
        now.memory = 8_000_000_000
        change(&now)
        return now
    }

    @Test func startsOnlyWithNobodyThere() {
        #expect(quiet().toStart == nil)
        #expect(quiet { $0.pluggedIn = false }.toStart == .power)
        #expect(quiet { $0.lidOpen = false }.toStart == .lid)
        #expect(quiet { $0.idle = 599 }.toStart == .use)
        #expect(quiet { $0.screenKeptOn = 0 }.toStart == .use)
        #expect(quiet { $0.busy = true }.toStart == .use)
        #expect(quiet { $0.memory = 5_000_000_000 }.toStart == .memory)
        #expect(quiet { $0.throttled = true }.toStart == .throttled)
    }

    @Test func stopsWhenSomeoneComesBack() {
        #expect(quiet { $0.memory = 0; $0.throttled = true }.toGoOn == nil, "the training itself takes the memory and heats the Mac")
        #expect(quiet { $0.idle = 0.4 }.toGoOn == .use)
        #expect(quiet { $0.busy = true }.toGoOn == .use)
        #expect(quiet { $0.screenKeptOn = 1 }.toGoOn == nil, "Chrome taking a picture of a page isn't a film")
        #expect(quiet { $0.screenKeptOn = 15 }.toGoOn == .use)
        #expect(quiet { $0.pluggedIn = false }.toGoOn == .power)
        #expect(quiet { $0.lidOpen = false }.toGoOn == .lid)
    }

    @Test func doesntKeepTheMacAwakeAllNight() {
        #expect(quiet { $0.idle = 0 }.worthStayingAwake)
        #expect(!quiet { $0.idle = 5000 }.worthStayingAwake)
        #expect(!quiet { $0.pluggedIn = false }.worthStayingAwake)
    }

    @Test func remembersTheNights() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TrainingLog(contentsOf: url) == TrainingLog())
        var log = TrainingLog()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        log.original = "a.gguf"
        log.upTo = date
        log.pending = TrainingLog.Pending(studied: [UUID()], minutes: 31, upTo: date)
        for number in 0..<40 {
            log.add(TrainingLog.Night(date: date, dictations: number, minutes: 30, before: Exam.Score(), after: Exam.Score(), accepted: number == 20))
        }
        try log.save(to: url)
        #expect(TrainingLog(contentsOf: url) == log)
        #expect(log.nights.count == 30)
        #expect(log.lastAccepted?.dictations == 20)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        log.forget()
        #expect(log.upTo == date, "what it was trained on isn't new again")
        #expect(log.lastAccepted == nil)
    }

    @Test func countsOnlyNewVoice() {
        var log = TrainingLog()
        let now = Date(), file = URL(fileURLWithPath: "/x.voice"), minute = 32_000 * 60
        let files = [(url: file, date: now.addingTimeInterval(-100), bytes: minute * 20), (url: file, date: now, bytes: minute * 11)]
        #expect(abs(log.newMinutes(files) - 31) < 0.01)
        log.upTo = now.addingTimeInterval(-100)
        #expect(abs(log.newMinutes(files) - 11) < 0.01)
    }

    @Test func deletesOnlyWhatWasLearned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VoiceStore(folder: folder), key = VoiceStore.newKey()
        let samples = ["uno", "dos", "tres"].map { VoiceSample(engine: "x", language: "es", heard: $0, pasted: $0, audio: [0]) }
        for sample in samples { try store.save(sample, key: key) }
        store.delete([samples[0].id, samples[2].id, UUID()])
        #expect(store.ids() == [samples[1].id])
    }
}
