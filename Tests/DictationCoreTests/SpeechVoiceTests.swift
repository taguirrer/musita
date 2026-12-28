import Testing
@testable import DictationCore

@Suite struct SpeechVoiceTests {
    private let monica = SpeechVoice(id: "com.apple.voice.compact.es-ES.Monica", name: "Mónica", language: "es-ES", quality: 1, isDefault: true)
    private let paulina = SpeechVoice(id: "com.apple.voice.compact.es-MX.Paulina", name: "Paulina", language: "es-MX", quality: 1)
    private let samantha = SpeechVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: 1, isDefault: true)
    private let karen = SpeechVoice(id: "com.apple.voice.super-compact.en-AU.Karen", name: "Karen", language: "en-AU", quality: 1)
    private let fred = SpeechVoice(id: "com.apple.speech.synthesis.voice.Fred", name: "Fred", language: "en-US", quality: 1)
    private let eddy = SpeechVoice(id: "com.apple.eloquence.es-ES.Eddy", name: "Eddy", language: "es-ES", quality: 1)
    private var all: [SpeechVoice] { [eddy, paulina, monica, fred, karen, samantha] }

    @Test func readsEachLanguageWithItsVoice() {
        #expect(SpeechVoice.choose(from: all, language: "es", fallback: "en") == monica)
        #expect(SpeechVoice.choose(from: all, language: "en", fallback: "es") == samantha)
    }

    @Test func prefersTheUsersAccent() {
        #expect(SpeechVoice.choose(from: all, language: "es", fallback: "es", preferred: ["en-AU", "es-MX"]) == paulina)
        #expect(SpeechVoice.choose(from: all, language: "en", fallback: "es", preferred: ["en-AU", "es-MX"]) == karen)
    }

    @Test func prefersAVoiceTheUserDownloaded() {
        let premium = SpeechVoice(id: "com.apple.voice.premium.es-MX.X", name: "X", language: "es-MX", quality: 3)
        #expect(SpeechVoice.choose(from: all + [premium], language: "es", fallback: "es", preferred: ["es-ES"]) == premium)
    }

    @Test func toyVoicesOnlyWhenThereIsNothingElse() {
        #expect(SpeechVoice.choose(from: [eddy, paulina], language: "es", fallback: "es") == paulina)
        #expect(SpeechVoice.choose(from: [eddy], language: "es", fallback: "es") == eddy)
    }

    @Test func aLanguageWithoutAVoiceFallsBackToTheApps() {
        #expect(SpeechVoice.choose(from: all, language: "eu", fallback: "es") == monica)
        #expect(SpeechVoice.choose(from: all, language: nil, fallback: "en") == samantha)
        #expect(SpeechVoice.choose(from: [], language: "es", fallback: "es") == nil)
    }

    @Test func saysTheLanguageOnlyWhenItIsClear() {
        #expect(SpeechVoice.language(of: "Mañana tenemos la reunión a las diez") == "es")
        #expect(SpeechVoice.language(of: "The meeting is tomorrow at half past ten") == "en")
        #expect(SpeechVoice.language(of: "1234") == nil)
    }
}
