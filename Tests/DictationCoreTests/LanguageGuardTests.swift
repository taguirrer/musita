import Foundation
import Testing
@testable import DictationCore

@Suite struct LanguageGuardTests {
    let automatic = LanguageGuard(language: nil, preferred: ["es-ES", "en-US"])

    @Test func keepsSpanishAndEnglishWhenDetecting() {
        #expect(automatic.fits("Mañana revisamos el presupuesto, ¿vale?"))
        #expect(automatic.fits("Hello."))
        #expect(automatic.fits("Ça marche, à demain. Grüße, Jürgen. Coração."))
        #expect(automatic.fits(""))
        #expect(automatic.fits("123, 456."))
    }

    @Test func rejectsTextInAnotherWritingSystem() {
        // What Cohere Transcribe wrote for a short Spanish "eh", and what the panel showed.
        #expect(!automatic.fits("え?"))
        #expect(!automatic.fits("はい。"))
        #expect(!automatic.fits("谢谢。"))
        #expect(!automatic.fits("네."))
        #expect(!automatic.fits("Ναι."))
        #expect(!automatic.fits("Да."))
        #expect(!automatic.fits("نعم"))
    }

    @Test func judgesByMostOfTheLetters() {
        // A foreign name in a sentence stays; a stray Latin letter doesn't save kana.
        #expect(automatic.fits("Mañana vamos a Tōkyō, cerca de 東京 tower."))
        #expect(!automatic.fits("OKです。"))
    }

    @Test func retriesInThePreferredLanguageTheEnginesKnow() {
        #expect(automatic.retry == "es")
        #expect(LanguageGuard(language: nil, preferred: ["ca-ES", "en-GB"]).retry == "en")
        #expect(LanguageGuard(language: nil, preferred: ["ja-JP"]).retry == "en")
        #expect(LanguageGuard(language: nil, preferred: []).retry == "en")
    }

    @Test func hearsAgainInTheUsersLanguage() throws {
        var asked: [String?] = []
        let text = automatic.transcribe { language in
            asked.append(language)
            return language == nil ? "え?" : "Eh."
        }
        #expect(text == "Eh.")
        #expect(asked == [nil, "es"])
    }

    @Test func asksOnceWhenTheFirstAnswerFits() {
        var asked: [String?] = []
        let text = automatic.transcribe { language in
            asked.append(language)
            return "Hola, ¿qué tal?"
        }
        #expect(text == "Hola, ¿qué tal?")
        #expect(asked == [nil])
    }

    @Test func dropsWhatIsStillForeign() {
        #expect(automatic.transcribe { _ in "はい。" } == "")
    }

    @Test func doesNotAskAgainForAChosenLanguage() {
        let spanish = LanguageGuard(language: "es", preferred: ["en-US"])
        #expect(spanish.retry == nil)
        var asked: [String?] = []
        let text = spanish.transcribe { language in
            asked.append(language)
            return "はい。"
        }
        #expect(text == "")
        #expect(asked == ["es"])
        // English words while dictating in Spanish are still Latin script.
        #expect(spanish.fits("Send the deck to John."))
    }

    @Test func passesEngineErrorsOn() {
        struct Broken: Error {}
        #expect(throws: Broken.self) { try automatic.transcribe { _ in throw Broken() } }
    }
}

@Suite struct SpeechGateTests {
    /// A detector that is as sure as the loudest sample of each 512.
    static func detector(_ samples: [Float]) -> [Float]? {
        stride(from: 0, to: samples.count, by: 512).map { samples[$0..<min(samples.count, $0 + 512)].max() ?? 0 }
    }

    @Test func aSoundWithoutAVoiceIsNotSpeech() {
        let breath = [Float](repeating: 0.16, count: 27_000)
        #expect(!Audio.mayHoldVoice(breath, certainties: Self.detector))
        #expect(!Audio.mayHoldVoice([], certainties: Self.detector))
        // One frame is enough for a short word, wherever it is.
        for place in [0, 13_000, 26_999] {
            var word = breath
            word[place] = 0.6
            #expect(Audio.mayHoldVoice(word, certainties: Self.detector))
        }
        // The detector failed: the engine decides.
        #expect(Audio.mayHoldVoice(breath) { _ in nil })
    }

    @Test func onlyTheSecondHearingCounts() {
        // Wrong at the start, before it has heard anything.
        #expect(!Audio.mayHoldVoice([Float](repeating: 0, count: 5120)) { [0.9] + [Float](repeating: 0.1, count: $0.count / 512 - 1) })
    }

    @Test func aVoiceLateInALongPieceIsFoundAndAnEarlyOneEndsTheSearch() {
        var long = [Float](repeating: 0, count: 25 * Audio.sampleRate)
        long[long.count - 100] = 0.8
        #expect(Audio.mayHoldVoice(long, certainties: Self.detector))
        long[1000] = 0.8
        var asked = 0
        #expect(Audio.mayHoldVoice(long) { asked += 1; return Self.detector($0) })
        #expect(asked == 1)
    }

    let rate = Audio.sampleRate
    let silenceLevel: Float = 0.004

    func room(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { _ in Float.random(in: -0.001...0.001) }
    }

    func tone(_ seconds: Double, _ amplitude: Float = 0.2) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { amplitude * sin(Float($0) * 0.12) + Float.random(in: -0.001...0.001) }
    }

    @Test func silenceHoldsNoSpeech() {
        #expect(!Audio.mayHoldSpeech(room(0.6), silenceLevel: silenceLevel))
        #expect(!Audio.mayHoldSpeech([Float](repeating: 0, count: rate / 2), silenceLevel: silenceLevel))
        #expect(!Audio.mayHoldSpeech([], silenceLevel: silenceLevel))
    }

    @Test func aClickHoldsNoSpeech() {
        // Loud, but for 40 ms: a key, a tap on the trackpad, the meeting button.
        let click = room(0.3) + tone(0.04, 0.3) + room(0.3)
        #expect(Audio.peakLevel(click) >= silenceLevel)
        #expect(!Audio.mayHoldSpeech(click, silenceLevel: silenceLevel))
    }

    @Test func aShortWordMayBeSpeech() {
        // About as much sound as a soft "sí".
        let word = room(0.2) + tone(0.12, 0.05) + room(0.2)
        #expect(Audio.mayHoldSpeech(word, silenceLevel: silenceLevel))
        let sentence = room(0.2) + tone(2) + room(0.2)
        #expect(Audio.soundSeconds(sentence, floor: silenceLevel) > 1.9)
    }
}
