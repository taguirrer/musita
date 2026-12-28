import Foundation
import Testing
@testable import DictationCore

@Suite struct TextCleanerTests {
    let cleaner = TextCleaner()

    @Test func removesFillersButNotWordsThatContainThem() {
        #expect(cleaner.clean("Eh, mañana, um, revisamos el tema.") == "Mañana, revisamos el tema.")
        #expect(cleaner.clean("El hummus y el álbum") == "El hummus y el álbum")
    }

    @Test func takesTheMarksOfAFillerWithIt() {
        #expect(cleaner.clean("Lo vemos luego. ¿Eh? Claro. ¡Eh! Bien.") == "Lo vemos luego. Claro. Bien.")
        #expect(cleaner.clean("¿Eh? ¿Mm? Sí.") == "Sí.")
        #expect(cleaner.clean("Eh? See you then. Um...? Fine.") == "See you then. Fine.")
        #expect(cleaner.clean("Bueno, ¿eh? vale") == "Bueno, vale")
        #expect(cleaner.clean("¿Eh?") == "")
        // The marks of a real question stay.
        #expect(cleaner.clean("¿Vienes mañana, eh?") == "¿Vienes mañana?")
        #expect(cleaner.clean("¿Eh, vienes? ¡Qué bien!") == "¿Vienes? ¡Qué bien!")
        #expect(cleaner.clean("¿Qué? ¿Cuándo?") == "¿Qué? ¿Cuándo?")
    }

    @Test func obeysLayoutCommands() {
        #expect(cleaner.clean("Hola equipo. Nueva línea. Mañana no estoy.") == "Hola equipo\nMañana no estoy.")
        #expect(cleaner.clean("first point, new paragraph, second point") == "First point\n\nSecond point")
    }

    @Test func dropsInventedSignOffsOnlyWhenAlone() {
        #expect(cleaner.clean(" Thanks for watching! ") == "")
        #expect(cleaner.clean("Tell them thanks for watching the demo") == "Tell them thanks for watching the demo")
        #expect(cleaner.clean("Gracias.") == "Gracias.")
    }

    @Test func dropsSoundTagsAndTidiesSpacing() {
        #expect(cleaner.clean("[Música]  hola ,  qué tal") == "Hola, qué tal")
    }

    @Test func leavesTextAloneWhenCleanupIsOff() {
        let plain = TextCleaner(removeFillers: false, spokenCommands: false)
        #expect(plain.clean("eh, nueva línea") == "Eh, nueva línea")
    }
}

@Suite struct PersonalDictionaryTests {
    let dictionary = PersonalDictionary(markdown: """
    # Dictionary
    ## Terms
    - Tanot · company
    - HubSpot
    ## Corrections
    - ChargeB; Charge B → Chargebee · billing
    - Javespot; Javes Pot → HubSpot
    - Sauros → Southwest · 2026-11-14
    not a list item → ignored
    """)

    @Test func readsTermsAndCorrections() {
        #expect(dictionary.vocabulary == ["Tanot", "HubSpot", "Chargebee", "Southwest"])
        #expect(dictionary.corrections.count == 3)
        #expect(dictionary.corrections[0].variants == ["ChargeB", "Charge B"])
    }

    @Test func correctsWholeWordsInAnyCase() {
        #expect(dictionary.apply(to: "El informe de chargeb y de Charge B, en javespot.")
            == "El informe de Chargebee y de Chargebee, en HubSpot.")
        #expect(dictionary.apply(to: "Dinosaurios y sauros") == "Dinosaurios y Southwest")
    }

    @Test func emptyDictionaryChangesNothing() {
        #expect(PersonalDictionary().apply(to: "texto") == "texto")
    }
}

@Suite struct HotkeyStateMachineTests {
    @Test func holdDictatesUntilRelease() {
        var machine = HotkeyStateMachine()
        #expect(machine.keyDown(at: 0) == .start)
        #expect(machine.keyDown(at: 0.5) == .none)
        #expect(machine.keyUp(at: 2) == .finish)
        #expect(machine.state == .idle)
    }

    @Test func singleTapRecordsNothing() {
        var machine = HotkeyStateMachine()
        _ = machine.keyDown(at: 0)
        #expect(machine.keyUp(at: 0.1) == .awaitSecondTap)
        #expect(machine.expire(at: 0.3) == .none)
        #expect(machine.expire(at: 0.6) == .cancel)
        #expect(machine.state == .idle)
    }

    @Test func doubleTapLocksUntilNextPress() {
        var machine = HotkeyStateMachine()
        _ = machine.keyDown(at: 0)
        _ = machine.keyUp(at: 0.1)
        #expect(machine.keyDown(at: 0.3) == .lock)
        #expect(machine.keyUp(at: 0.4) == .none)
        #expect(machine.expire(at: 1) == .none)
        #expect(machine.otherKey(isEscape: false) == .none)
        #expect(machine.keyDown(at: 20) == .finish)
        #expect(machine.keyUp(at: 20.1) == .none)
        #expect(machine.state == .idle)
    }

    @Test func anotherKeyWhileHoldingIsAShortcutNotADictation() {
        var machine = HotkeyStateMachine()
        _ = machine.keyDown(at: 0)
        #expect(machine.otherKey(isEscape: false) == .cancel)
        #expect(machine.keyUp(at: 1) == .none)
    }

    @Test func escapeCancelsHandsFree() {
        var machine = HotkeyStateMachine()
        #expect(machine.toggleLocked() == .start)
        #expect(machine.otherKey(isEscape: true) == .cancel)
        #expect(machine.isRecording == false)
    }
}

@Suite struct AudioTests {
    @Test func peakLevelFindsTheLoudStretch() {
        let quiet = [Float](repeating: 0.0005, count: Audio.sampleRate)
        let loud = [Float](repeating: 0.1, count: Audio.sampleRate / 5)
        #expect(Audio.peakLevel(quiet) < 0.004)
        #expect(Audio.peakLevel(quiet + loud + quiet) > 0.09)
        #expect(Audio.seconds(quiet) == 1)
    }
}

@Suite struct DictionaryFileTests {
    @Test func survivesBeingWrittenAndReadBack() {
        let original = PersonalDictionary(entries: [
            .init(term: "Chargebee", misheard: "ChargeB;  Charge B", note: "billing"),
            .init(term: "Tanot"),
            .init(term: "  ", misheard: "dropped"),
        ])
        let reread = PersonalDictionary(markdown: original.markdown)
        #expect(reread.entries.map(\.term) == ["Tanot", "Chargebee"])
        #expect(reread.entries[1].variants == ["ChargeB", "Charge B"])
        #expect(reread.entries[1].note == "billing")
        #expect(reread.markdown == PersonalDictionary(markdown: reread.markdown).markdown)
    }

    @Test func emptyDictionaryFileHasNoEntries() {
        #expect(PersonalDictionary(markdown: PersonalDictionary().markdown).entries.isEmpty)
    }
}

@Suite struct SnippetTests {
    let snippets = [
        Snippet(trigger: "my email", expansion: "name@example.com"),
        Snippet(trigger: "firma", expansion: "Un saludo,\nNombre"),
        Snippet(trigger: "", expansion: "never used"),
    ]

    @Test func aDictationThatIsOnlyTheTriggerBecomesTheExpansion() {
        #expect(Snippets.apply(snippets, to: "My email.") == "name@example.com")
        #expect(Snippets.apply(snippets, to: "Firma") == "Un saludo,\nNombre")
    }

    @Test func expandsInsideASentenceOnWholeWords() {
        #expect(Snippets.apply(snippets, to: "Send it to my email, please.") == "Send it to name@example.com, please.")
        #expect(Snippets.apply(snippets, to: "Lo confirma hoy.") == "Lo confirma hoy.")
    }

    @Test func savesAndLoads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("musita-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Snippets.save(snippets, to: url)
        #expect(Snippets.load(url) == snippets)
        #expect(Snippets.load(url.appendingPathExtension("missing")).isEmpty)
    }
}

@Suite struct HistoryTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("musita-history-\(UUID().uuidString).json")
    }

    @Test func keepsNewestFirstAndCountsWords() {
        let store = HistoryStore(url: nil)
        let now = Date()
        store.add(Dictation(date: now.addingTimeInterval(-90_000), text: "uno dos tres", audioSeconds: 3, engine: "e"))
        store.add(Dictation(date: now, text: "four five", audioSeconds: 3, engine: "e"))
        #expect(store.items.first?.text == "four five")
        let stats = store.stats(now: now)
        #expect(stats.dictations == 2)
        #expect(stats.words == 5)
        #expect(stats.wordsToday == 2)
        #expect(stats.wordsPerMinute == 50)
        #expect(HistoryStore.Stats().wordsPerMinute == 0)
    }

    @Test func persistsBetweenLaunches() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = HistoryStore(url: url)
        first.add(Dictation(text: "hola", audioSeconds: 1, engine: "e", app: "Notes"))
        let second = HistoryStore(url: url)
        #expect(second.items.map(\.text) == ["hola"])
        #expect(second.items.first?.app == "Notes")
        second.remove(id: second.items[0].id)
        #expect(HistoryStore(url: url).items.isEmpty)
    }

    @Test func countsDaysInARow() {
        let store = HistoryStore(url: nil)
        let now = Date(), day = 86_400.0
        #expect(store.stats(now: now).streak == 0)
        // Yesterday and the day before, nothing today yet: the streak still stands.
        for back in [1.0, 2.0, 2.0, 4.0] {
            store.add(Dictation(date: now.addingTimeInterval(-back * day), text: "x", audioSeconds: 1, engine: "e"))
        }
        #expect(store.stats(now: now).streak == 2)
        store.add(Dictation(date: now, text: "x", audioSeconds: 1, engine: "e"))
        #expect(store.stats(now: now).streak == 3)
    }

    @Test func dropsWhatIsOlderThanTheRetention() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = HistoryStore(url: url)
        store.add(Dictation(date: Date().addingTimeInterval(-2 * 86_400), text: "old", audioSeconds: 1, engine: "e"))
        store.add(Dictation(text: "new", audioSeconds: 1, engine: "e"))
        store.retention = .day
        #expect(store.items.map(\.text) == ["new"])
    }

    @Test func turnedOffItForgetsOnQuitAndDeletesTheFile() {
        let url = temporaryURL()
        HistoryStore(url: url).add(Dictation(text: "private", audioSeconds: 1, engine: "e"))
        #expect(FileManager.default.fileExists(atPath: url.path))
        let store = HistoryStore(url: url, retention: .off)
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        store.add(Dictation(text: "in memory", audioSeconds: 1, engine: "e"))
        #expect(store.items.count == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

@Suite struct SilenceTrimmerTests {
    let trimmer = SilenceTrimmer()
    let rate = Audio.sampleRate

    /// A tone standing in for speech, over a faint hiss standing in for the room.
    func speech(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { 0.2 * sin(Float($0) * 0.12) + Float.random(in: -0.001...0.001) }
    }

    func pause(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { _ in Float.random(in: -0.001...0.001) }
    }

    @Test func shortensLongPauses() {
        let audio = speech(2) + pause(30) + speech(2)
        let trimmed = trimmer.trim(audio)
        let seconds = Audio.seconds(trimmed)
        // 4 s of speech, a kept pause of 0.4 s, and the hangover on both sides of it.
        #expect(seconds > 4.3 && seconds < 5, "got \(seconds) s")
    }

    @Test func keepsShortPausesBetweenWords() {
        let audio = speech(1) + pause(0.5) + speech(1)
        #expect(trimmer.trim(audio).count == audio.count)
    }

    @Test func trimsLongSilenceAtTheEdges() {
        let audio = pause(10) + speech(2) + pause(10)
        let seconds = Audio.seconds(trimmer.trim(audio))
        #expect(seconds > 2 && seconds < 3, "got \(seconds) s")
    }

    @Test func leavesSilenceAndTinyRecordingsAlone() {
        let silence = pause(3)
        #expect(trimmer.trim(silence).count <= silence.count)
        let tiny: [Float] = [0.1, 0.2]
        #expect(trimmer.trim(tiny) == tiny)
    }

    @Test func keepsAQuietSpeakerInANoisyRoom() {
        // Speech only a few times louder than the room must still count as speech.
        let room = { (seconds: Double) in (0..<Int(seconds * Double(self.rate))).map { _ in Float.random(in: -0.02...0.02) } }
        let quiet = (0..<rate).map { 0.06 * sin(Float($0) * 0.1) + Float.random(in: -0.02...0.02) }
        let audio = quiet + room(5) + quiet
        let seconds = Audio.seconds(trimmer.trim(audio))
        #expect(seconds > 2.3 && seconds < 3.2, "got \(seconds) s")
    }
}

@Suite struct ChunkerTests {
    let chunker = Chunker()
    let rate = Audio.sampleRate

    func speech(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { 0.2 * sin(Float($0) * 0.12) + Float.random(in: -0.001...0.001) }
    }

    func pause(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { _ in Float.random(in: -0.001...0.001) }
    }

    @Test func waitsUntilThereIsEnough() {
        #expect(chunker.cut(speech(5) + pause(1) + speech(5)) == nil)
    }

    @Test func cutsInTheMiddleOfAPause() {
        let audio = speech(22) + pause(1) + speech(3)
        let cut = try! #require(chunker.cut(audio))
        let seconds = Double(cut) / Double(rate)
        #expect(seconds > 22.2 && seconds < 22.8, "cut at \(seconds) s")
    }

    @Test func waitsForAPauseWhileTalking() {
        #expect(chunker.cut(speech(25)) == nil)
    }

    @Test func cutsAnywayAtTheLongest() {
        let cut = try! #require(chunker.cut(speech(31)))
        let seconds = Double(cut) / Double(rate)
        #expect(seconds >= 20 && seconds <= 30, "cut at \(seconds) s")
    }

    @Test func takesAShortPauseOnlyNearTheLongest() {
        let audio = speech(22) + pause(0.3) + speech(3)
        #expect(chunker.cut(audio) == nil)
        let cut = try! #require(chunker.cut(audio + speech(4)))
        let seconds = Double(cut) / Double(rate)
        #expect(seconds > 22 && seconds < 22.3, "cut at \(seconds) s")
    }

    @Test func ignoresPausesBeforeTheShortest() {
        let audio = speech(5) + pause(2) + speech(17)
        #expect(chunker.cut(audio) == nil)
    }

    @Test func leavesRoomForWhatIsCarriedOver() {
        let audio = speech(12) + pause(1) + speech(3)
        #expect(chunker.cut(audio) == nil)
        #expect(chunker.cut(audio, carried: 10) != nil)
        let cut = try! #require(chunker.cut(speech(31), carried: 10))
        #expect(Double(cut) / Double(rate) <= 20)
    }
}
