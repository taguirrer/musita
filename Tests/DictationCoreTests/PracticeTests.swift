import Foundation
import Testing
@testable import DictationCore

@Suite struct PracticeTests {
    private let store = LearnedStore(url: nil)

    /// Notes a word and returns it.
    private func note(_ heard: String = "Matías", _ meant: String = "Mathieu") -> LearnedPair {
        guard case let .noted(pair) = store.record(Mishearing(heard: heard, meant: meant), isWord: { _ in true }, isOrdinary: { _ in false }) else {
            fatalError("not noted")
        }
        return pair
    }

    @Test func everySentenceHasTheWordOnceAndPassesItsOwnCheck() {
        for (language, lines) in Practice.sentences {
            #expect(Set(lines).count == lines.count && lines.count >= 3 * Practice.count)
            for line in lines {
                #expect(line.components(separatedBy: "{x}").count == 2, "\(language): \(line)")
                let read = line.replacingOccurrences(of: "{x}", with: "Mathieu")
                #expect(Practice.matches(read, word: "Mathieu", heard: line.replacingOccurrences(of: "{x}", with: "Matías")))
            }
        }
        #expect(Set(Practice.sentences.keys) == Set(TeachableEngine.allCases.flatMap(\.languages)))
        #expect(Practice.lines(for: note(), language: "fr").isEmpty)
    }

    @Test func noSentenceComesBackUntilAllAreRead() throws {
        let id = note().id
        var read: [String] = []
        for _ in 0..<3 {
            let lines = Practice.lines(for: try #require(store.pairs.first), language: "es")
            #expect(lines.count == Practice.count)
            read += lines
            for _ in lines { store.practiced(id: id, recording: UUID()) }
        }
        #expect(Set(read).count == 15)
        #expect(read.allSatisfy { $0.contains("Mathieu") })
        #expect(store.pairs[0].practiced == 15 && store.pairs[0].recordings.count == 15)
        #expect(store.pairs[0].sightings == 1, "reading it isn't having to fix it")
    }

    @Test func oneInFiveIsForTheExam() {
        #expect((0..<10).map { TrainingSet.isForExam(Practice.id($0)) } == [false, true, false, false, false, false, true, false, false, false])
    }

    @Test func tellsAnotherSentence() {
        let line = "Ayer estuvimos hablando de Charge Bee un buen rato."
        func matches(_ heard: String) -> Bool { Practice.matches(line, word: "Charge Bee", heard: heard) }
        #expect(matches("Ayer estuvimos hablando de Charge Bee un buen rato"))
        #expect(matches("ayer estuvimos hablando de char y bi un buen rato"), "the word is what it doesn't know")
        #expect(matches("Ayer estuvimos hablando un buen rato."))
        #expect(!matches(""))
        #expect(!matches("Mañana te cuento lo de Charge Bee."))
        #expect(!matches("Ayer estuvimos hablando."))
        #expect(!matches("Ayer estuvimos hablando de Charge Bee un buen rato. No, espera, esta no era, la repito otra vez."))
    }

    @Test func tellsABadRecording() {
        let rate = Audio.sampleRate
        func tone(_ seconds: Double) -> [Float] {
            let quiet = [Float](repeating: 0, count: rate / 5)
            return quiet + (0..<Int(seconds * Double(rate))).map { 0.2 * sin(Float($0) * 0.1) } + quiet
        }
        #expect(Practice.problem([Float](repeating: 0, count: rate * 3), silenceLevel: 0.004) == .silent)
        #expect(Practice.problem(tone(0.3), silenceLevel: 0.004) == .short)
        #expect(Practice.problem(tone(31), silenceLevel: 0.004) == .long)
        #expect(Practice.problem(tone(3), silenceLevel: 0.004) == nil)
    }

    /// What was read is known: it isn't put right, nor left out for its language.
    @Test func whatWasReadIsTrainedOnAsItIs() {
        func candidate(_ text: String, practiced: Bool) -> TrainingSet.Candidate {
            var sample = VoiceSample(engine: "", language: "ca", heard: "", pasted: text, audio: [Float](repeating: 0, count: 80_000))
            while TrainingSet.isForExam(sample.id) { sample.id = UUID() }
            sample.practiced = practiced ? true : nil
            return TrainingSet.Candidate(sample)
        }
        let notes = [LearnedPair(heard: "lista", meant: "Lizta")]
        let set = TrainingSet([candidate("Apunta Lizta en la lista", practiced: true), candidate("la lista", practiced: false)],
                              languages: ["es", "en"], notes: notes)
        #expect(set.study.map(\.text) == ["Apunta Lizta en la lista"])
    }

    @Test func aWordIsLearnedWhenTheExamSaysSo() {
        _ = note("Javespot", "HubSpot")
        _ = note()
        func pair(_ meant: String) -> LearnedPair { store.pairs.first { $0.meant == meant }! }
        #expect(!pair("Mathieu").isLearned)
        store.examined([("Mathieu", Exam.Tally(said: 3, found: 2)), ("hubspot", Exam.Tally(said: 2, found: 2)), ("Otro", Exam.Tally(said: 1, found: 1))], of: .cohere)
        #expect(!pair("Mathieu").isLearned && pair("Mathieu").result == Exam.Tally(said: 3, found: 2))
        #expect(pair("HubSpot").isLearned)
        // Nobody said it this time: it stays as it was.
        store.examined([("Mathieu", Exam.Tally(said: 1, found: 1)), ("HubSpot", Exam.Tally())], of: .cohere)
        #expect(pair("Mathieu").isLearned && pair("HubSpot").isLearned)
        // The user had to fix it again.
        #expect(!note().isLearned)
        store.unlearned(by: .cohere)
        #expect(store.pairs.allSatisfy { $0.result == nil })
    }

    @Test func whatOneEngineLearnedTheOtherHasnt() throws {
        _ = note()
        func seen(_ engine: TeachableEngine) -> LearnedPair { store.pairs[0].seen(with: engine) }
        store.examined([("Mathieu", Exam.Tally(said: 1, found: 1))], of: .whisper)
        #expect(seen(.whisper).isLearned && !seen(.cohere).isLearned && seen(.cohere).result == nil)
        store.unlearned(by: .cohere)
        #expect(seen(.whisper).isLearned, "Whisper's own model is still in use")
        store.unlearned(by: .whisper)
        #expect(store.pairs[0].result == nil)
        // Before Whisper could be taught, nobody said whose it was.
        var earlier = LearnedPair(heard: "a", meant: "b")
        earlier.result = Exam.Tally(said: 1, found: 1)
        #expect(earlier.seen(with: .cohere).isLearned && !earlier.seen(with: .whisper).isLearned)
    }

    @Test func marksCountNameByName() {
        let names = ["HubSpot", "Charge Bee", "Mathieu"].map(Exam.words)
        var marks = Exam.Marks()
        marks.add(reference: "HubSpot y Charge Bee", heard: "Hubspot y charge bee", names: names)
        marks.add(reference: "abre HubSpot", heard: "abre Javespot y Mathieu", names: names)
        #expect(marks.names == [Exam.Tally(said: 2, found: 1), Exam.Tally(said: 1, found: 1), Exam.Tally()])
        #expect(marks.own == Exam.Score(words: 6, errors: 3, said: 3, found: 2, invented: 1))
    }

    /// Those written before there was practice.
    @Test func readsEarlierNotes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID()
        try Data("""
        [{"id":"\(id)","heard":"Matías","meant":"Mathieu","kind":"noted","heardIsReal":true,"sightings":2,"lastSeen":0,"recordings":[]}]
        """.utf8).write(to: url)
        let store = LearnedStore(url: url)
        #expect(store.pairs.map(\.practiced) == [0] && store.pairs[0].result == nil)
        store.practiced(id: id, recording: UUID())
        store.examined([("Mathieu", Exam.Tally(said: 1, found: 1))], of: .whisper)
        #expect(LearnedStore(url: url).pairs == store.pairs && store.pairs[0].isLearned)
    }
}
