import DictationCore
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Picks between a name in the dictation and one on screen that sounds alike ("Matías" or
/// "Mathieu"), from where the dictation is going. Names on screen settle it when they can; otherwise the language
/// model built into macOS 26 is asked, on this Mac, and may only answer with one of the
/// options, so it can't write anything of its own. Without that model the word stays as heard.
enum WordChooser {
    /// One place in a dictation where a word is in doubt. The first option is what was heard.
    struct Question {
        let sentence: String
        let options: [String]
    }

    /// The longest a dictation waits for an answer before going out as heard.
    private static let patience: TimeInterval = 2.5

    static var modelIsAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    /// Loads the model ahead of the first question, which otherwise takes a couple of seconds.
    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), modelIsAvailable {
            LanguageModelSession(instructions: instructions).prewarm()
        }
        #endif
    }

    /// The index of the option to use. Never fails: in doubt, 0, the word as heard.
    static func choose(_ question: Question, context: ScreenContext) async -> Int {
        // A name written on screen beats any guess.
        let shown = question.options.map(context.shows)
        if shown.filter({ $0 }).count == 1, let index = shown.firstIndex(of: true) { return index }
        guard modelIsAvailable else { return 0 }

        return await withTaskGroup(of: Int?.self) { group in
            group.addTask { await ask(question, context: context) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? 0
        }
    }

    private static let instructions = """
    A dictation app wrote a sentence and is unsure about one word or name, shown as ___. Pick the option that \
    belongs there. Go by the names on screen and the language of the sentence. Option 1 is what the app heard: keep it unless something clearly points to another option.
    """

    static func prompt(_ question: Question, context: ScreenContext) -> String {
        var lines: [String] = []
        if !context.app.isEmpty { lines.append("App: \(context.app)") }
        if !context.window.isEmpty { lines.append("Window: \(context.window.prefix(80))") }
        if !context.names.isEmpty { lines.append("Names on screen: " + context.names.joined(separator: ", ")) }
        if let language = ScreenContext.language(of: question.sentence) { lines.append("Sentence language: \(language)") }
        lines.append("Sentence: \(question.sentence)")
        lines.append("Options: " + question.options.enumerated().map { "\($0.offset + 1) = \($0.element)" }.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }

    private static func ask(_ question: Question, context: ScreenContext) async -> Int? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            do {
                let session = LanguageModelSession(instructions: instructions)
                // Greedy, so the same dictation in the same place always gets the same word.
                let pick = try await session.respond(to: prompt(question, context: context), generating: Pick.self,
                                                     options: GenerationOptions(sampling: .greedy)).content.option
                return question.options.indices.contains(pick - 1) ? pick - 1 : nil
            } catch is CancellationError {
                // Out of patience: the word goes out as heard.
            } catch {
                Log.write("chooser: \(error.localizedDescription)")
            }
        }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct Pick {
    @Guide(description: "The number of the option that belongs in the blank")
    var option: Int
}
#endif
