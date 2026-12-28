import DictationCore
import Engines
import Foundation

/// `Musita --examine`: has each of several models transcribe the same audio and prints how many
/// words and names it got right, a JSON line per model. The app runs it as a program apart after
/// training (`NightRun`), so a model that brings the engine down doesn't take the app with it.
/// It is the engine the app dictates with, on the very file it would load.
enum Examiner {
    struct Request: Codable {
        /// Paths of the models, each marked in turn.
        var models: [String]
        /// The folder of sentences read by others.
        var speech: String
        var names: [String]
        /// Let the engine tell the language of the sentences too.
        var automatic: Bool
        var log: String
    }

    /// One of the sentences `prepare.py` fetched.
    private struct Sentence: Decodable {
        var file: String
        var use: String
        var language: String
        var text: String
    }

    static func run() -> Never {
        leaveWithParent()
        do {
            let input = FileHandle.standardInput
            let reader = SampleBlocks.Reader { try input.read(upToCount: $0) ?? Data() }
            guard let request = try reader.head(Request.self) else { exit(2) }
            var own: [(text: String, language: String?, audio: [Float])] = []
            while let next = try reader.head(SampleBlocks.Dictation.self) {
                own.append((next.text, next.language, try reader.audio(next.samples)))
            }
            let speech = URL(fileURLWithPath: request.speech)
            let sentences = try JSONDecoder().decode([Sentence].self, from: Data(contentsOf: speech.appendingPathComponent("sentences.json")))
                .filter { $0.use == "exam" }
            let names = request.names.map(Exam.words)
            for path in request.models {
                let engine = TranscribeCppEngine(model: URL(fileURLWithPath: path), logURL: URL(fileURLWithPath: request.log))
                try engine.load()
                var marks = Exam.Marks()
                for item in own {
                    marks.add(reference: item.text, heard: try hear(engine, item.audio, item.language), names: names)
                }
                for sentence in sentences {
                    let audio = SampleBlocks.samples(try Data(contentsOf: speech.appendingPathComponent(sentence.file)))
                    let heard = try hear(engine, audio, request.automatic ? nil : sentence.language)
                    marks.general[sentence.language] = (marks.general[sentence.language] ?? Exam.Score()) + Exam.Score(reference: sentence.text, heard: heard)
                }
                // ggml aborts if the program ends with a model still on the GPU.
                engine.unload()
                FileHandle.standardOutput.write(try JSONEncoder().encode(marks) + Data("\n".utf8))
            }
            exit(0)
        } catch {
            // Without its message: nothing here may repeat a dictation.
            FileHandle.standardError.write(Data("\(type(of: error))\n".utf8))
            _exit(1)
        }
    }

    /// A recording the engine can't do at all counts as nothing heard.
    private static func hear(_ engine: TranscribeCppEngine, _ audio: [Float], _ language: String?) throws -> String {
        (try? engine.hear(audio, language: language, vocabulary: [], timings: false).text) ?? ""
    }

    /// If the app goes, nobody is left to stop this when the user comes back.
    private static func leaveWithParent() {
        let parent = getppid()
        Thread.detachNewThread {
            while getppid() == parent { sleep(1) }
            _exit(1)
        }
    }
}
