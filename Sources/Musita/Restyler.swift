import DictationCore
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Rewrites a dictation in the chosen style with the language model built into macOS 26, on
/// this Mac. What it writes is never pasted on its own: the pill shows it and the user picks
/// it or the dictation as spoken. In a test of twelve Spanish dictations it got the casual and
/// semi-formal styles right about ten times in twelve and the very formal one far less often,
/// with mistakes that read well and change the meaning; larger local models did no better.
enum Restyler {
    /// The longest a dictation waits for the rewrite before going out as spoken. The model took
    /// under two seconds for every one of the test dictations once warm.
    private static let patience: TimeInterval = 5

    static var isAvailable: Bool { WordChooser.modelIsAvailable }

    /// Loads the model while the user speaks; the first answer otherwise takes a few seconds.
    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            LanguageModelSession(instructions: Style.instructions).prewarm()
        }
        #endif
    }

    /// The dictation in `style`, or nil if the model isn't there, fails or takes too long.
    static func rewrite(_ text: String, style: Style) async -> String? {
        guard style != .asIs, isAvailable else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask { await ask(text, style: style) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func ask(_ text: String, style: Style) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            do {
                let session = LanguageModelSession(instructions: Style.instructions)
                // Greedy, so the same dictation in the same style always reads the same.
                return try await session.respond(to: style.prompt(for: text), generating: Rewrite.self,
                                                 options: GenerationOptions(sampling: .greedy)).content.text
            } catch is CancellationError {
                // Out of patience: the dictation goes out as spoken.
            } catch {
                Log.write("style: \(error.localizedDescription)")
            }
        }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct Rewrite {
    @Guide(description: "The dictation rewritten in the requested style, in the same language")
    var text: String
}
#endif
