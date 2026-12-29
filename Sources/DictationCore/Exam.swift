import Foundation

/// Tells whether a model trained on the user's voice hears them better than the one in use, and
/// hears everything else no worse. What it compares are counts, never texts.
public enum Exam {
    /// What a model made of some audio whose text is known.
    public struct Score: Codable, Equatable {
        public var words = 0
        /// Words missing, extra or changed.
        public var errors = 0
        /// Times the user's names were said, written where they were said, and written elsewhere.
        public var said = 0, found = 0, invented = 0

        public init(words: Int = 0, errors: Int = 0, said: Int = 0, found: Int = 0, invented: Int = 0) {
            self.words = words
            self.errors = errors
            self.said = said
            self.found = found
            self.invented = invented
        }

        public init(reference: String, heard: String, names: [[String]] = []) {
            let right = Exam.words(reference), written = Exam.words(heard)
            words = right.count
            errors = Exam.distance(right, written)
            for name in names {
                let there = Exam.times(name, in: right), got = Exam.times(name, in: written)
                said += there
                found += min(there, got)
                invented += max(0, got - there)
            }
        }

        public static func + (a: Score, b: Score) -> Score {
            Score(words: a.words + b.words, errors: a.errors + b.errors, said: a.said + b.said,
                  found: a.found + b.found, invented: a.invented + b.invented)
        }

        /// Names found, less those written where the text has something else.
        var names: Int { found - invented }

        /// Share of words wrong.
        public var rate: Double { words > 0 ? Double(errors) / Double(words) : 0 }
    }

    /// How one of the user's names did: times it was said, and written where it was.
    public struct Tally: Codable, Equatable {
        public var said: Int
        public var found: Int

        public init(said: Int = 0, found: Int = 0) {
            self.said = said
            self.found = found
        }

        public static func + (a: Tally, b: Tally) -> Tally { Tally(said: a.said + b.said, found: a.found + b.found) }
    }

    /// One tally per name, in their order.
    public static func tallies(reference: String, heard: String, names: [[String]]) -> [Tally] {
        let right = words(reference), written = words(heard)
        return names.map { name in
            let there = times(name, in: right)
            return Tally(said: there, found: min(there, times(name, in: written)))
        }
    }

    /// A model's marks: on the user's dictations kept for the exam, and on sentences read by
    /// strangers, by language.
    public struct Marks: Codable, Equatable {
        public var own: Score
        public var general: [String: Score]
        /// Name by name, in the order they were asked about: which they are isn't repeated.
        public var names: [Tally]

        public init(own: Score = Score(), general: [String: Score] = [:], names: [Tally] = []) {
            self.own = own
            self.general = general
            self.names = names
        }

        /// Adds one of the user's dictations.
        public mutating func add(reference: String, heard: String, names asked: [[String]]) {
            own = own + Score(reference: reference, heard: heard, names: asked)
            let more = Exam.tallies(reference: reference, heard: heard, names: asked)
            names = names.isEmpty ? more : zip(names, more).map { $0 + $1 }
        }
    }

    public enum Verdict: Equatable {
        case better
        /// Nothing to tell them apart with.
        case nothingToExamine
        case fewerNames, worseWithTheUser, worseInGeneral(String)
    }

    /// How much worse than the original a model may be at general speech, in words wrong. The same
    /// model measured on other sentences moves by 0.3 points; training on a voice took up to 0.3.
    static let tolerance = 0.005

    /// A name written where the text has something else doesn't rule a model out if it gets more of
    /// them right: the text is what the user pasted, and may hold a mistake they let go.
    /// - Parameters:
    ///   - trained: the new model's marks.
    ///   - current: those of the one in use.
    ///   - original: those of the one that was downloaded. General speech is held against it, not
    ///     against the one in use, or a little lost each night would never show.
    public static func verdict(trained: Marks, current: Marks, original: Marks) -> Verdict {
        guard current.own.words > 0, !original.general.isEmpty else { return .nothingToExamine }
        for (language, before) in original.general.sorted(by: { $0.key < $1.key }) {
            guard let after = trained.general[language], after.words == before.words else { return .nothingToExamine }
            if after.rate > before.rate + tolerance { return .worseInGeneral(language) }
        }
        if trained.own.errors > min(current.own.errors, original.own.errors) { return .worseWithTheUser }
        if trained.own.found >= current.own.found, trained.own.names > current.own.names { return .better }
        // With no name left to get right, fewer mistakes will do.
        let namesAreDone = current.own.found == current.own.said && trained.own.names == current.own.names
        return namesAreDone && trained.own.errors < current.own.errors ? .better : .fewerNames
    }

    // MARK: Words

    /// Lower case, without punctuation. Accents stay: in Spanish they change words. What Catalan
    /// joins with an apostrophe are two words, or a name after one ("d'Anna") would never be found.
    public static func words(_ text: String) -> [String] {
        let plain = text.lowercased().precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")
        return String(plain.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "'" ? $0 : " " }).split(separator: " ").flatMap { word in
            let letters = Array(word)
            guard letters.count > 2, letters[1] == "'", "dlmnst".contains(letters[0]) else { return [String(word)] }
            return [String(letters[..<2]), String(letters[2...])]
        }
    }

    /// How often a name, of one word or several, is in a text.
    static func times(_ name: [String], in text: [String]) -> Int {
        guard !name.isEmpty, text.count >= name.count else { return 0 }
        return (0...text.count - name.count).filter { text[$0..<$0 + name.count].elementsEqual(name) }.count
    }

    /// Words to take out of one and put in to make it the other.
    static func insertionsAndDeletions(_ a: [String], _ b: [String]) -> Int {
        let difference = b.difference(from: a)
        return difference.insertions.count + difference.removals.count
    }

    /// Words to change, take out or put in to make one the other.
    static func distance(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }
}
