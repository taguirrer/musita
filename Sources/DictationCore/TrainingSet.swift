import CryptoKit
import Foundation
import NaturalLanguage

/// Which of the kept dictations a night's training learns from, which it is examined on, and the
/// names that count in the exam.
///
/// One in five, always the same ones, is never trained on: a model is only known to be better by
/// what it makes of something it hasn't seen.
public struct TrainingSet {
    public struct Item: Equatable {
        public var id: UUID
        /// What was said, as best known.
        public var text: String
        /// What the engine was asked for in that dictation; nil if it was left to tell.
        public var language: String?
        public var seconds: Double
    }

    /// The model learns up to this many seconds at a time. In pieces, longer dictations took more
    /// time and taught nothing (training/spike).
    public static let longest = 30.0
    static let shortest = 0.5
    /// The newest this many, so a night is enough.
    static let mostToStudy = 400, mostToExamine = 80

    public private(set) var study: [Item] = []
    public private(set) var exam: [Item] = []
    /// Names and jargon the user has fixed, as they should be written. An everyday word they
    /// fixed ("cuenta" → "cuentas") isn't one: it may be right anywhere, and counts with the rest.
    public private(set) var names: [String] = []

    public var studySeconds: Double { study.reduce(0) { $0 + $1.seconds } }

    /// What is looked at of a dictation, without its audio.
    public struct Candidate {
        public var sample: VoiceSample
        public var seconds: Double

        public init(_ sample: VoiceSample) {
            seconds = Audio.seconds(sample.audio)
            self.sample = sample
            self.sample.audio = []
        }
    }

    /// - Parameters:
    ///   - languages: those the engine is taught in; dictations in another are left out.
    ///   - notes: the pronunciations noted from the user's fixes.
    ///   - everyday: those of the words given that are everyday ones.
    ///   - misspelt: those that are an everyday one typed without its accent.
    public init(_ candidates: [Candidate], languages: [String], notes: [LearnedPair], everyday: (Set<String>) -> Set<String> = { _ in [] },
                misspelt: (Set<String>) -> Set<String> = { _ in [] }) {
        let noted = notes.filter { $0.kind == .noted }
        let usable = candidates.filter { candidate in
            let sample = candidate.sample
            return sample.doubtful != true && candidate.seconds >= Self.shortest
                && (sample.practiced == true || languages.contains(Self.language(of: sample, among: languages)))
        }
        let fixedWords = Set(usable.flatMap { $0.sample.fixes.flatMap { EditDiff.words($0.meant) } })
        let typos = misspelt(fixedWords), ordinary = everyday(fixedWords)
        var fixed: [String] = []
        for candidate in usable.sorted(by: { $0.sample.date < $1.sample.date }) {
            let sample = candidate.sample
            guard !sample.fixes.contains(where: { EditDiff.words($0.meant).contains(where: typos.contains) }) else { continue }
            let text = Self.said(sample, notes: noted)
            // "siiiii" is a way of writing, not of saying: it isn't what the engine should learn.
            guard !Exam.words(text).isEmpty, !EditDiff.isStretched(Mishearing(heard: "", meant: text)) else { continue }
            let item = Item(id: sample.id, text: text, language: sample.language, seconds: candidate.seconds)
            if Self.isForExam(sample.id) { exam.append(item) } else if candidate.seconds <= Self.longest { study.append(item) }
            fixed += sample.fixes.map(\.meant).filter { !EditDiff.words($0).allSatisfy(ordinary.contains) }
        }
        study = Array(study.suffix(Self.mostToStudy))
        exam = Array(exam.suffix(Self.mostToExamine))
        var seen: Set<[String]> = []
        names = (noted.map(\.meant) + fixed).filter { name in
            let words = Exam.words(name)
            return !words.isEmpty && seen.insert(words).inserted
        }
    }

    /// A fixed fifth, by its id.
    public static func isForExam(_ id: UUID) -> Bool {
        Array(SHA256.hash(data: Data(id.uuidString.utf8)))[0] < 52
    }

    /// What was said: the text with the user's fixes in, and with the words noted that can only
    /// have been the one meant ("Javespot") put right where the user didn't bother to.
    static func said(_ sample: VoiceSample, notes: [LearnedPair]) -> String {
        var text = sample.text
        if sample.practiced == true { return text }
        for note in notes where !note.heardIsReal && !note.heard.isEmpty {
            let pattern = "(?<!\\w)\(NSRegularExpression.escapedPattern(for: note.heard))(?!\\w)"
            text = text.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: note.meant),
                                             options: [.regularExpression, .caseInsensitive])
        }
        // "nueva línea" was pasted as a line break; what was said were words.
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The one asked for or, if it was left to the engine, the one the text is in. A text too
    /// short to tell is taken to be in the first of `languages`.
    static func language(of sample: VoiceSample, among languages: [String]) -> String {
        if let language = sample.language { return language }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = LanguageGuard.offered.map { NLLanguage($0) }
        recognizer.processString(sample.text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.8 else { return languages[0] }
        return best.key.rawValue
    }
}
