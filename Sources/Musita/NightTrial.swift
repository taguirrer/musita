import AppKit
import DictationCore
import Engines
import Foundation

/// `Musita --train <folder> [cohere|whisper]`: a whole night of `NightTraining` with the kept
/// dictations, in a folder of its own and changing nothing: the model in use stays and no
/// recording is deleted. It makes do with a minute of voice, where the app wants ten. It prints
/// what the log would say, which is only counts. As the app does, it waits until nobody is using
/// the Mac and stops when someone comes back; run again, it goes on from what it has.
enum NightTrial {
    static func run(in folder: URL, _ engine: TeachableEngine) -> Never {
        Log.prints = true
        _ = NSApplication.shared  // for the spelling checker
        let pieces = TrainingPieces(folder: folder.appendingPathComponent("Pieces"))
        let work = folder.appendingPathComponent("New"), state = folder.appendingPathComponent("State.json")
        guard let original = EngineLocator.original(of: engine) else { leave("there is no model of \(engine.rawValue) to teach", 1) }
        let run = NightRun(NightRun.Places(engine: engine, pieces: pieces, voice: VoiceStore(folder: Settings.voiceFolder), work: work,
                                           original: original, current: nil, adapter: nil), language: Settings.language,
                           vocabulary: PersonalDictionary(contentsOf: Settings.dictionaryURLs).vocabulary, least: 60)
        var log = TrainingLog(contentsOf: state)
        if !FileManager.default.fileExists(atPath: NightRun.model(in: work, of: original).path) { log.pending = nil }
        let notes = LearnedStore.peek(Settings.learnedURL)
        var started = false
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            let now = MacState.conditions(busy: false, givesBack: 0)
            if started {
                if let why = now.toGoOn {
                    run.stop()
                    say("stopped: \(why)")
                }
            } else if pieces.isReady, now.toStart == nil {
                started = true
                let pending = log.pending
                Thread.detachNewThread {
                    do {
                        let outcome = try run.run(notes: notes, pending: pending, onStep: { say("\($0)") }, onTrained: { made in
                            log.pending = made
                            try? log.save(to: state)
                        })
                        NightTraining.write(outcome)
                        for (name, marks) in [("original", outcome.original), ("new", outcome.trained)] { say("\(name): \(marks)") }
                        leave("\(outcome.verdict)", 0)
                    } catch { leave("\(error is Helper.Failure || error is NightRun.Failure ? error.localizedDescription : String(describing: type(of: error)))", 1) }
                }
            }
        }
        if !pieces.isReady {
            Thread.detachNewThread {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try pieces.fetch { say(String(format: "pieces: %.0f %%", $0 * 100)) }
                } catch { leave(error.localizedDescription, 1) }
            }
        }
        RunLoop.main.run()
        exit(0)
    }

    private static func say(_ line: String) {
        Log.write("trial: \(line)")
    }

    private static func leave(_ line: String, _ status: Int32) -> Never {
        say(line)
        Log.flush()
        exit(status)
    }
}
