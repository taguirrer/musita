import Foundation
import NaturalLanguage

/// Has macOS bring the word taggers `Stutter` needs. A Mac comes with those of a few languages,
/// often English alone; without one, repeated words stay in and nothing says why. macOS downloads
/// them itself, from Apple, once some app asks.
public final class WordTaggers {
    /// The languages offered in Settings that macOS has a word tagger for. Catalan has none, and
    /// asked for one macOS doesn't say so: it never answers.
    static let known: Set<String> = ["es", "en", "fr", "de", "it", "pt"]

    /// Asks for a tagger; the answer is nil when it came, or why it didn't. It may never come.
    typealias Fetch = (_ language: String, _ answer: @escaping (_ failure: String?) -> Void) -> Void

    private let isHere: (String) -> Bool
    private let fetch: Fetch
    /// How long to wait for an answer before writing down that there is none.
    private let patience: TimeInterval
    private let log: (String) -> Void
    /// Everything here runs in it: not even looking for a tagger holds up the caller.
    private let queue = DispatchQueue(label: "musita.word-taggers", qos: .utility)
    /// The languages already looked at since the app opened. On `queue`.
    private var settled: Set<String> = []
    /// The ones asked for and not answered yet. On `queue`.
    private var waiting: Set<String> = []

    public convenience init(log: @escaping (String) -> Void) {
        self.init(isHere: Self.isOnThisMac, fetch: Self.askMacOS, patience: 120, log: log)
    }

    init(isHere: @escaping (String) -> Bool, fetch: @escaping Fetch, patience: TimeInterval, log: @escaping (String) -> Void) {
        self.isHere = isHere
        self.fetch = fetch
        self.patience = patience
        self.log = log
    }

    /// The languages whose tagger the user's dictations need.
    /// - Parameters:
    ///   - language: the one chosen in Settings, or nil to detect it.
    ///   - preferred: the Mac's preferred languages (`Locale.preferredLanguages`), what there is
    ///     to go by until something is dictated.
    ///   - heard: a dictation, when there is one: with no language chosen, it may be in another.
    public static func languages(chosen language: String?, preferred: [String], heard: String? = nil) -> Set<String> {
        if let language { return known.intersection([language]) }
        let codes = preferred.map { String($0.prefix { $0.isLetter }).lowercased() }
        return known.intersection(codes + [heard.flatMap(self.language)].compactMap { $0 })
    }

    /// The language of `text`, if there is enough of it to be sure.
    private static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard text.count >= 40, let (language, sureness) = recognizer.languageHypotheses(withMaximum: 1).first,
              sureness >= 0.9 else { return nil }
        return language.rawValue
    }

    /// Asks for the taggers of `languages` that aren't on this Mac, each once until the app is
    /// opened again. Returns at once.
    public func bring(_ languages: @escaping @autoclosure () -> Set<String>) {
        queue.async { [self] in
            for language in languages().subtracting(settled).sorted() {
                settled.insert(language)
                guard !isHere(language) else { continue }
                log("word tagger: asking macOS for '\(language)'")
                waiting.insert(language)
                fetch(language) { [weak self] failure in self?.queue.async { self?.answered(language, failure) } }
                queue.asyncAfter(deadline: .now() + patience) { [weak self] in
                    guard let self, self.waiting.contains(language) else { return }
                    self.log("word tagger: no answer about '\(language)', its repeated words stay in for now")
                }
            }
        }
    }

    private func answered(_ language: String, _ failure: String?) {
        waiting.remove(language)
        log(failure.map { "word tagger: macOS can't bring '\(language)', its repeated words stay in: \($0)" }
            ?? "word tagger: '\(language)' is here")
    }

    /// Waits for what has been asked so far, for the tests.
    func flush() { queue.sync {} }

    // MARK: macOS

    private static func isOnThisMac(_ language: String) -> Bool {
        NLTagger.availableTagSchemes(for: .word, language: NLLanguage(rawValue: language)).contains(.lexicalClass)
    }

    private static func askMacOS(_ language: String, answer: @escaping (String?) -> Void) {
        NLTagger.requestAssets(for: NLLanguage(rawValue: language), tagScheme: .lexicalClass) { result, error in
            answer(result == .available ? nil : error?.localizedDescription ?? "not available")
        }
    }
}
