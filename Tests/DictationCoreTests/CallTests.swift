import Foundation
import Testing
@testable import DictationCore

@Suite struct CallTests {
    private let teams = "/Applications/Microsoft Teams.app/Contents/"
    private func process(_ id: UInt32, _ bundle: String, _ path: String, mic: Bool = false, plays: Bool = false) -> AudioProcess {
        AudioProcess(id: id, bundleID: bundle, path: path, usesMicrophone: mic, plays: plays)
    }

    // MARK: Which app is the call

    @Test func callIsHeardThroughAllOfItsApp() {
        var finder = CallFinder()
        let found = finder.processes(in: [
            process(1, "com.microsoft.teams2.modulehost", teams + "Helpers/Microsoft Teams ModuleHost.app/Contents/MacOS/x", mic: true, plays: true),
            process(2, "com.microsoft.teams2.helper", teams + "Helpers/Microsoft Teams WebView.app/Contents/MacOS/y"),
            process(3, "com.spotify.client", "/Applications/Spotify.app/Contents/MacOS/Spotify", plays: true),
        ])
        #expect(found == [1, 2])
    }

    @Test func listeningOrPlayingAloneIsNoCall() {
        var finder = CallFinder()
        #expect(finder.processes(in: [
            process(1, "a", "/Applications/Recorder.app/Contents/MacOS/a", mic: true),
            process(2, "b", "/Applications/Music.app/Contents/MacOS/b", plays: true),
            process(3, "com.apple.CoreSpeech", "/System/Library/x/corespeechd", mic: true, plays: true),
        ]) == [])
    }

    @Test func anAppThatOnlyTakesTheMacsSoundHearsNoMicrophone() {
        let sound = "NSAudioCaptureUsageDescription", microphone = "NSMicrophoneUsageDescription"
        #expect(AudioProcess.hearsOnlyTheMac { [sound].contains($0) })
        #expect(!AudioProcess.hearsOnlyTheMac { [sound, microphone].contains($0) })
        #expect(!AudioProcess.hearsOnlyTheMac { [microphone].contains($0) })
        // One that says nothing may still be in a call.
        #expect(!AudioProcess.hearsOnlyTheMac { _ in false })
    }

    @Test func callStaysWhenItMutes() {
        var finder = CallFinder()
        let path = "/Applications/Google Chrome.app/Contents/Helpers/Google Chrome Helper.app/Contents/MacOS/h"
        #expect(finder.processes(in: [process(7, "com.google.Chrome.helper", path, mic: true, plays: true)]) == [7])
        #expect(finder.processes(in: [process(7, "com.google.Chrome.helper", path, plays: true),
                                             process(9, "com.google.Chrome.helper", path)]) == [7, 9])
        #expect(finder.processes(in: []) == [])
    }

    @Test func onlySafarisOwnPagesAreItsCall() {
        var finder = CallFinder()
        let path = "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
        #expect(finder.processes(in: [process(1, "com.apple.WebKit.GPU", path, mic: true, plays: true),
                                             process(2, "com.apple.WebKit.GPU", path, plays: true)]) == [1])
    }

    // MARK: The track

    @Test func trackPutsSilenceWhereNothingCame() {
        var track = TimedTrack()
        track.append([1, 1], at: 100)  // within the slack: follows on
        #expect(track.count == 2)
        track.append([2, 2], at: 16_000)
        #expect(track.count == 16_002)
        #expect(track.samples(from: 15_999) == [0, 2, 2])
    }

    @Test func trackKeepsItsIndexesAfterDiscarding() {
        var track = TimedTrack()
        track.append([1, 2, 3, 4], at: 0)
        track.discard(upTo: 2)
        #expect(track.count == 4)
        #expect(track.samples(from: 0) == [3, 4])
        #expect(track.samples(from: 3) == [4])
        track.fill(to: 6)
        #expect(track.samples(from: 3) == [4, 0, 0])
        track.fill(to: 1)
        #expect(track.count == 6)
        track.discard(upTo: 100)
        #expect(track.count == 6)
    }

    // MARK: The transcript

    private func text(_ parts: [CallTranscript.Part]) -> String { CallTranscript.text(parts, me: "Tú", others: "Los demás") }

    @Test func turnsInOrder() {
        #expect(text([
            .init(.me, start: 1, end: 3, text: "Hola, ¿qué tal?"),
            .init(.me, start: 3725, end: 3727, text: "Adiós."),
            .init(.others, start: 4, end: 6, text: "Muy bien."),
            .init(.others, start: 7, end: 9, text: "¿Empezamos?"),
        ]) == "[0:00:01] Tú: Hola, ¿qué tal?\n[0:00:04] Los demás: Muy bien. ¿Empezamos?\n[1:02:05] Tú: Adiós.")
    }

    @Test func longTurnGetsATimeEveryMinute() {
        let parts = (0..<4).map { CallTranscript.Part(.others, start: Double($0) * 25, end: Double($0) * 25 + 24, text: "t\($0)") }
        #expect(text(parts) == "[0:00:00] Los demás: t0 t1\n[0:00:50] Los demás: t2 t3")
    }

    @Test func echoIsTakenOut() {
        let others = CallTranscript.Part(.others, start: 10, end: 20, text: "La entrega del proyecto es el jueves que viene y Marta revisa los números.")
        // Heard a little differently through the speakers.
        #expect(CallTranscript.withoutEcho([others, .init(.me, start: 10.2, end: 20.3, text: "la entrega del proyecto es el jueves que tiene y Marta revisa los números")]) == [others])
        // The user's words in the same stretch stay.
        let mixed = CallTranscript.withoutEcho([others, .init(.me, start: 10, end: 24, text: "La entrega del proyecto es el jueves que viene y Marta revisa los números. Perfecto, yo preparo la presentación.")])
        #expect(mixed.last?.text == "Perfecto, yo preparo la presentación.")
    }

    @Test func theUsersOwnWordsAreNoEcho() {
        let others = CallTranscript.Part(.others, start: 10, end: 20, text: "Entonces la entrega es el jueves, ¿vale?")
        let mine = CallTranscript.Part(.me, start: 21, end: 23, text: "Vale, la entrega es para todos.")
        #expect(CallTranscript.withoutEcho([others, mine]) == [others, mine])
        // The same words said much later are the user's.
        let later = CallTranscript.Part(.me, start: 300, end: 303, text: "Entonces la entrega es el jueves.")
        #expect(CallTranscript.withoutEcho([others, later]) == [others, later])
    }

    // MARK: Cutting turns

    private func tone(_ seconds: Double) -> [Float] { (0..<Int(seconds * 16_000)).map { 0.2 * sin(Float($0) * 0.1) } }
    private func quiet(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 16_000)) }

    @Test func turnIsCutWhenTheSpeakerStops() throws {
        #expect(Chunker.turns.cut(tone(6) + quiet(0.5)) == nil)
        let cut = try #require(Chunker.turns.cut(tone(6) + quiet(1.2)))
        #expect(abs(Double(cut) / 16_000 - 6.6) < 0.1)
        // Silence is let go of too, and doesn't pile up.
        #expect(Chunker.turns.cut(quiet(6)) != nil)
    }

    @Test func speechSpan() {
        let span = SilenceTrimmer.speechSpan(quiet(2) + tone(3) + quiet(1))
        #expect(abs(span.start - 2) < 0.05)
        #expect(abs(span.end - 5) < 0.05)
        #expect(SilenceTrimmer.speechSpan(quiet(1)).start == 0)
    }

    // MARK: Echo in the audio

    /// Both sides of a call with both talking in turns, then at once: the microphone, the call.
    private func call(echo: Float) -> (microphone: [Float], call: TimedTrack) {
        let others = tone(5) + quiet(5) + tone(5)
        let mine = quiet(5) + tone(4) + quiet(3) + tone(3)
        var track = TimedTrack()
        track.append(others, at: 0)
        var generator = SystemRandomNumberGenerator()
        // 50 ms late, as from a speaker, in a room with a little noise.
        let microphone = mine.indices.map { index in
            mine[index] + (index >= 800 ? others[index - 800] * echo : 0) + Float.random(in: -0.001...0.001, using: &generator)
        }
        return (microphone, track)
    }

    private func level(_ samples: [Float], _ from: Double, _ to: Double) -> Float { Audio.rms(samples[Int(from * 16_000)..<Int(to * 16_000)]) }

    @Test func echoIsSilencedAndTheUserIsNot() {
        let (microphone, track) = call(echo: 0.2)
        let cleaned = EchoGate().clean(microphone, call: track.levels, from: 0)
        #expect(level(microphone, 1, 4) > 0.02)
        #expect(level(cleaned, 1, 4) == 0)
        #expect(Array(cleaned[6 * 16_000..<8 * 16_000]) == Array(microphone[6 * 16_000..<8 * 16_000]))
        // Talking over the others.
        #expect(Array(cleaned[13 * 16_000..<14 * 16_000]) == Array(microphone[13 * 16_000..<14 * 16_000]))
    }

    @Test func withHeadphonesNothingOfTheUsersIsLost() {
        let (microphone, track) = call(echo: 0)
        let cleaned = EchoGate().clean(microphone, call: track.levels, from: 0)
        #expect(abs(level(cleaned, 5, 15) - level(microphone, 5, 15)) < 0.001)
        // Nor without a call.
        #expect(EchoGate().clean(microphone, call: [], from: 0) == microphone)
    }

    @Test func gateRemembersTheEcho() {
        let (microphone, track) = call(echo: 0.2)
        var gate = EchoGate()
        gate.learn(microphone[..<(5 * 16_000)], call: track.levels, from: 0)
        // Half a second is too little to go by on its own.
        let piece = Array(microphone[16_000..<24_000])
        #expect(EchoGate().clean(piece, call: track.levels, from: 50) == piece)
        #expect(level(gate.clean(piece, call: track.levels, from: 50), 0, 0.5) == 0)
    }

    @Test func levelsOutliveTheAudio() {
        var track = TimedTrack()
        track.append(tone(1), at: 0)
        track.discard(upTo: 16_000)
        track.append(tone(1), at: 32_000)
        #expect(track.levels.count == 150)
        #expect(track.levels[10] > 0.1 && track.levels[75] == 0 && track.levels[120] > 0.1)
    }

    // MARK: When a call starts and ends

    private func teams(mic: Bool, plays: Bool) -> [AudioProcess] {
        [process(1, "com.microsoft.teams2.modulehost", teams + "Helpers/Microsoft Teams ModuleHost.app/Contents/MacOS/x", mic: mic, plays: plays)]
    }
    private let teamsApp = "/Applications/Microsoft Teams.app"

    /// What is said, and when, looking every two seconds at what `state` gives.
    private func events(_ seconds: Int, _ state: (Int) -> [AudioProcess]) -> [Int: CallWatch.Event] {
        var watch = CallWatch(), found: [Int: CallWatch.Event] = [:]
        for now in stride(from: 0, through: seconds, by: 2) { found[now] = watch.look(at: state(now), now: Double(now)) }
        return found
    }

    @Test func aCallBeginsAndEnds() {
        let found = events(100) { teams(mic: $0 >= 10 && $0 < 60, plays: $0 >= 10 && $0 < 60) }
        #expect(found == [14: .began(app: teamsApp), 66: .ended(app: teamsApp)])
    }

    @Test func aMomentIsNoCallNorItsEnd() {
        #expect(events(40) { teams(mic: $0 == 10 || $0 == 12, plays: true) }.isEmpty)
        // Changing headphones.
        #expect(events(60) { now in teams(mic: now < 30 || now > 32, plays: now < 30 || now > 32) } == [4: .began(app: teamsApp)])
    }

    @Test func withoutTheMicrophoneItMayBeOver() {
        // Muted for half a minute: nothing. For longer: asked, then again a call, then over.
        #expect(events(60) { teams(mic: $0 < 10 || $0 > 40, plays: true) } == [4: .began(app: teamsApp)])
        let found = events(200) { teams(mic: $0 < 10 || (100..<150).contains($0), plays: $0 < 150) }
        #expect(found == [4: .began(app: teamsApp), 70: .doubtful(app: teamsApp), 104: .began(app: teamsApp), 156: .ended(app: teamsApp)])
        // Over for good while something else played.
        #expect(events(200) { teams(mic: $0 < 10, plays: $0 < 120) } == [4: .began(app: teamsApp), 70: .doubtful(app: teamsApp), 126: .ended(app: teamsApp)])
    }

    @Test func recordingMusicIsNoCall() {
        let studio = AudioProcess(id: 1, bundleID: "daw", path: "/Applications/DAW.app/Contents/MacOS/daw", usesMicrophone: true, plays: true, isStudio: true)
        #expect(events(40) { _ in [studio] }.isEmpty)
        var finder = CallFinder()
        #expect(finder.processes(in: [studio]) == [])
    }

    @Test func silenceIsToldBeforeTheEnd() {
        var watch = CallWatch(), since: [Int: TimeInterval?] = [:]
        // Quiet for a moment at 20, and for good from 30.
        for now in stride(from: 0, through: 40, by: 2) {
            let isOn = now < 30 && now != 20
            _ = watch.look(at: teams(mic: isOn, plays: isOn), now: Double(now))
            since[now] = watch.silentSince
        }
        #expect(since[18] == .some(nil) && since[20] == 20 && since[22] == .some(nil))
        #expect(since[30] == 30 && since[34] == 30 && since[38] == .some(nil))
    }

    // MARK: Where the recording is cut

    /// Samples numbered from `start`, to see which are left.
    private func track(_ start: Int, _ end: Int) -> [Float] { (start..<end).map(Float.init) }

    @Test func nothingIsCutWhileTheCallIsOn() {
        let cut = CallCut()
        #expect(cut.ready(track(5, 20), from: 5, of: .me) == track(5, 20))
        #expect(cut.rest(track(5, 20), from: 5, of: .others) == track(5, 20))
        #expect(cut.end == nil)
    }

    @Test func whatFollowsTheCallIsLeftOut() {
        var cut = CallCut()
        // In the middle of a sentence begun at 5. The tracks didn't start together.
        cut.fellSilent(microphone: 12, call: 14)
        #expect(cut.ready(track(5, 20), from: 5, of: .me) == track(5, 12))
        #expect(cut.ready(track(5, 20), from: 5, of: .others) == track(5, 14))
        cut.ended()
        #expect(cut.end == 14)
        #expect(cut.rest(track(5, 30), from: 5, of: .me) == track(5, 12))
        #expect(cut.rest(track(5, 30), from: 5, of: .others) == track(5, 14))
        // The microphone gave nothing, but the others were heard.
        var deaf = CallCut()
        deaf.fellSilent(microphone: -3, call: 14)
        deaf.ended()
        #expect(deaf.end == 14 && deaf.rest(track(5, 30), from: 5, of: .others) == track(5, 14))
        // All of it came after.
        #expect(cut.rest(track(15, 30), from: 15, of: .me).isEmpty)
    }

    @Test func whatWaitedComesBackIfTheCallGoesOn() {
        var cut = CallCut()
        cut.fellSilent(microphone: 12, call: nil)
        #expect(cut.ready(track(12, 20), from: 12, of: .me).isEmpty)
        // Stopped by the user before knowing: all of it is kept.
        #expect(cut.rest(track(12, 20), from: 12, of: .me) == track(12, 20))
        cut.goesOn()
        #expect(cut.ready(track(12, 20), from: 12, of: .me) == track(12, 20))
        // "Keep going", once it was over.
        cut.fellSilent(microphone: 25, call: nil)
        cut.ended()
        cut.goesOn()
        #expect(cut.rest(track(12, 40), from: 12, of: .me) == track(12, 40))
        #expect(cut.end == nil)
    }

    // MARK: Its language

    @Test func usualLanguageIsLearned() {
        var language = SpokenLanguage()
        #expect(language.usual == nil)
        language.heard("Nosotros vamos a tomar una decisión durante enero.")
        #expect(language.usual == nil)
        language.heard("Estamos hablando con distintos proveedores y con distintas fábricas para la primavera.")
        #expect(language.usual == "es")
        // Half and half: each piece is left to the engine.
        language.heard("We are talking to several suppliers and we want to make a decision in January, so please send us the documents this week.")
        #expect(language.usual == nil)
    }

    @Test func guardAsksForTheLikelyLanguage() {
        var asked: [String?] = []
        _ = LanguageGuard(language: nil, preferred: ["es-ES"]).transcribe(likely: "it") { asked.append($0); return "sì" }
        _ = LanguageGuard(language: "en", preferred: ["es-ES"]).transcribe(likely: "it") { asked.append($0); return "yes" }
        #expect(asked == ["it", "en"])
    }
}
