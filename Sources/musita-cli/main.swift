import DictationCore
import Engines
import Foundation

// Transcribes audio files with the same engines, cleanup and dictionary as the app, without the
// microphone or any permission. For checking an install and comparing engines.
//
//   musita-cli [--engine automatic|cohere|whisper|apple] [--language es] [--dictionary FILE] [--raw] [--pieces] [--drawn-out] [--speakers] AUDIO...
//
// --pieces transcribes the way the app does a long dictation: cut at pauses into pieces of
// 20–30 s, long pauses shortened, a sentence cut in two heard again with the next piece.
// --drawn-out writes the vowels held in the audio as they sounded ("siiiii").
// --speakers tells apart the people in it, a line per turn, as in a meeting.
//   musita-cli --doctor

var engineChoice = EngineChoice.automatic
var language: String?
var dictionaryURLs: [URL] = []
var raw = false
var pieces = false
var drawnOut = false
var speakers = false
var files: [String] = []

var arguments = Array(CommandLine.arguments.dropFirst())
func value(for option: String) -> String {
    guard !arguments.isEmpty else { fail("\(option) needs a value") }
    return arguments.removeFirst()
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("musita-cli: \(message)\n".utf8))
    // Not `exit`: ggml aborts in it when a model is loaded.
    fflush(stdout)
    _exit(1)
}

func doctor() {
    switch EngineLocator.cohereModel() {
    case let .success(model): print("Cohere Transcribe model: \(model.path)")
    case let .failure(error): print("Cohere Transcribe: not available — \(error.message)")
    }
    let models = EngineLocator.whisperModels()
    print("Whisper models: \(models.isEmpty ? "none" : "")")
    for (index, model) in models.enumerated() { print("  \(model.path)\(index == 0 ? "  (default)" : "")") }
    print("Apple's model: \(AppleEngine.isAvailable ? "available" : "needs macOS 26")")
    print("Voice-activity model: \(EngineLocator.vadModel()?.path ?? "none")")
    print("Speaker model: \(EngineLocator.speakerModel()?.path ?? "none")")
}

while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--doctor":
        doctor()
        exit(0)
    case "--engine":
        let name = value(for: argument)
        guard let choice = EngineChoice(rawValue: name) else { fail("unknown engine '\(name)'") }
        engineChoice = choice
    case "--language": language = value(for: argument)
    case "--dictionary": dictionaryURLs.append(URL(fileURLWithPath: value(for: argument)))
    case "--raw": raw = true
    case "--pieces": pieces = true
    case "--drawn-out": drawnOut = true
    case "--speakers": speakers = true
    case "-h", "--help":
        print("usage: musita-cli [--engine automatic|cohere|whisper|apple] [--language es] [--dictionary FILE] [--raw] [--pieces] [--drawn-out] [--speakers] AUDIO...")
        print("       musita-cli --doctor")
        exit(0)
    default: files.append(argument)
    }
}
guard !files.isEmpty else { fail("no audio file (try --help)") }

func note(_ message: String) { FileHandle.standardError.write(Data("\(message)\n".utf8)) }

do {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("musita-cli-engine.log")
    let engine = try engineChoice.make(language: language, logURL: log)
    var started = Date()
    try engine.load()
    note(String(format: "%@ loaded in %.2f s", engine.name, Date().timeIntervalSince(started)))

    let voiceDetector = VoiceDetector.installed()
    let dictionary = PersonalDictionary(contentsOf: dictionaryURLs)
    let cleaner = TextCleaner(takesBack: true)  // as the app comes
    // As the app does: text in a writing system the user doesn't write in is heard again.
    let languages = LanguageGuard(language: language, preferred: Locale.preferredLanguages)
    var stretches: [DrawnOut.Stretch] = []
    let hear = { (audio: [Float], vocabulary: [String], before: String, carry: inout SentenceCarry, isLast: Bool) in
        var words: [TimedWord] = []
        let text = try languages.transcribe {
            let heard = try engine.hearAddresses(audio, language: $0, vocabulary: vocabulary, timings: drawnOut || !isLast)
            words = heard.words
            return heard.text
        }
        let (kept, sound) = carry.settle(Heard(text: text, words: text.isEmpty ? [] : words), in: audio, isLast: isLast)
        if drawnOut, !kept.text.isEmpty {
            let found = DrawnOut.stretches(in: sound, words: kept.words)
            for sound in DrawnOut.sounds(in: sound, shortest: 0.5) { note(String(format: "  held: %.2f s at %.2f", sound.seconds, sound.start)) }
            stretches += DrawnOut.shifted(found, after: before)
        }
        return kept.text
    }
    if speakers {
        guard let model = EngineLocator.speakerModel() else { fail("the speaker model is missing: turn on “Tell people apart” in Musita") }
        let listener = SpeakerEngine(model: model, logURL: log)
        try listener.load()
        for file in files {
            let samples = try Resampler.load(URL(fileURLWithPath: file)), stream = try listener.stream()
            started = Date()
            var said: [CallTranscript.Part] = [], sent = 0
            while sent < samples.count {
                let cut = Chunker.turns.cut(samples[sent..<min(samples.count, sent + 40 * Audio.sampleRate)]) ?? samples.count - sent
                let piece = Array(samples[sent..<sent + cut]), start = Double(sent) / Double(Audio.sampleRate)
                sent += cut
                try stream.hear(piece, at: start)
                let (speech, kept) = SilenceTrimmer().cut(piece)
                guard Audio.mayHoldSpeech(speech, silenceLevel: 0.004), voiceDetector?.mayHoldVoice(speech) ?? true else { continue }
                var words: [TimedWord] = []
                let text = try languages.transcribe {
                    let heard = try engine.hearAddresses(speech, language: $0, vocabulary: engine.usesVocabulary ? dictionary.vocabulary : [], timings: true)
                    words = heard.words
                    return heard.text
                }
                guard !text.isEmpty, !TextCleaner.isInvention(text) else { continue }
                said.append(CallTranscript.Part(.me, piece: piece, at: start, kept: kept, heard: Heard(text: text, words: words)))
            }
            let turns = try stream.finish()
            note(String(format: "%@: %.1f s of audio in %.2f s, %d people", file, Audio.seconds(samples), Date().timeIntervalSince(started),
                        Set(turns.map(\.speaker)).count))
            let told = CallTranscript.telling(.me, by: turns, in: said)
            print(CallTranscript.text(told, me: "All", others: "", person: { "Person \($0)" }))
        }
        listener.unload()
        files = []
    }
    for file in files {
        let samples = try Resampler.load(URL(fileURLWithPath: file))
        started = Date()
        let vocabulary = engine.usesVocabulary ? dictionary.vocabulary : []
        var text = ""
        stretches = []
        var carry = SentenceCarry()
        if pieces {
            let cutter = try AudioPieces(URL(fileURLWithPath: file))
            var parts: [String] = []
            while let piece = try cutter.next(carried: carry.seconds)?.samples {
                let speech = SilenceTrimmer().trim(carry.audio + piece)
                let pieceStarted = Date()
                let holdsSpeech = Audio.mayHoldSpeech(speech, silenceLevel: 0.004) && voiceDetector?.mayHoldVoice(speech) ?? true
                let part = holdsSpeech ? try hear(speech, vocabulary, parts.joined(separator: " "), &carry, cutter.isAtEnd) : ""
                note(String(format: "  piece %d: %.1f s (%.1f s after pauses) in %.2f s: %@", parts.count + 1,
                            Audio.seconds(piece), Audio.seconds(speech), Date().timeIntervalSince(pieceStarted), part))
                if !part.isEmpty, !TextCleaner.isInvention(part) { parts.append(part) }
            }
            if !carry.text.isEmpty { parts.append(carry.text) }
            text = parts.joined(separator: " ")
        } else {
            text = try hear(samples, vocabulary, "", &carry, true)
        }
        note(String(format: "%@: %.1f s of audio in %.2f s", file, Audio.seconds(samples), Date().timeIntervalSince(started)))
        print(DrawnOut.apply(stretches, to: raw ? text : dictionary.apply(to: cleaner.clean(text))))
    }
    engine.unload()
} catch {
    fail(error.localizedDescription)
}
