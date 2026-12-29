import Foundation

/// How alike two words sound, judged from their spelling: accents, case and spaces are dropped,
/// a few spellings that share a sound are folded together, and what is left is compared letter
/// by letter. Crude, but it tells a misheard word (Matías / Mathieu, charge bee / Chargebee)
/// from a change of mind (lunes / martes) better than asking a language model does.
public enum SoundAlike {
    private static let folds: [(String, String)] = [
        ("th", "t"), ("ph", "f"), ("sh", "x"), ("ch", "x"), ("j", "x"), ("h", ""), ("ee", "i"), ("y", "i"),
        ("w", "u"), ("v", "b"), ("z", "s"), ("c", "k"), ("q", "k"),
    ]

    static func key(_ text: String) -> [Character] {
        var key = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
        for (spelling, sound) in folds { key = key.replacingOccurrences(of: spelling, with: sound) }
        var letters: [Character] = []
        for letter in key where letter != letters.last { letters.append(letter) }  // "ll", "tt": once
        return letters
    }

    /// 1 for the same sound, 0 for nothing in common.
    public static func similarity(_ a: String, _ b: String) -> Double {
        similarity(key(a), key(b))
    }

    /// The same for two `key`s, for comparing one with many.
    static func similarity(_ x: [Character], _ y: [Character]) -> Double {
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...y.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (x[i - 1] == y[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count))
    }
}

/// A word the model wrote and what the user changed it to.
public struct Mishearing: Codable, Equatable, Hashable, Sendable {
    public let heard: String
    public let meant: String

    public init(heard: String, meant: String) {
        self.heard = heard
        self.meant = meant
    }
}

/// Finds what the user fixed by hand in a dictation: compares the text that was pasted with
/// the text field's contents some time later, which may hold other text before and after.
public enum EditDiff {
    /// Words without the punctuation around them.
    public static func words(_ text: String) -> [String] { wordRanges(text).map { String(text[$0]) } }

    /// Where each of `words` is in the text.
    private static func wordRanges(_ text: String) -> [Range<String.Index>] {
        let around = CharacterSet.punctuationCharacters.union(.symbols)
        return text.split(whereSeparator: \.isWhitespace).compactMap { piece in
            let scalars = piece.unicodeScalars
            guard let first = scalars.firstIndex(where: { !around.contains($0) }),
                  let last = scalars.lastIndex(where: { !around.contains($0) }) else { return nil }
            return first..<scalars.index(after: last)
        }
    }

    /// Pairs of positions of the words both texts share, in order (longest common subsequence).
    private static func matches(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }

    /// How much of the pasted text is still there, word for word: 1 is all of it.
    public static func survival(pasted: String, edited: String) -> Double {
        let a = words(pasted)
        return a.isEmpty ? 0 : Double(matches(a, words(edited)).count) / Double(a.count)
    }

    /// Whether `edited` still holds the dictation closely enough to read corrections from it:
    /// most of its words, and all but one of a short one.
    public static func holds(pasted: String, edited: String) -> Bool {
        let a = words(pasted)
        guard a.count >= 2 else { return false }
        let kept = matches(a, words(edited)).count
        return a.count < 5 ? kept >= a.count - 1 : Double(kept) >= 0.6 * Double(a.count)
    }

    /// What the user did to a dictation.
    public struct Edits: Equatable {
        /// Words replaced by something that sounds alike, each pair once however many times
        /// it was fixed.
        public var corrections: [Mishearing] = []
        /// The pasted text with each correction put in where the user made it, and only there:
        /// the same word may be right elsewhere in it. Nil without corrections.
        public var corrected: String?
        /// Other words were replaced too: the engine may have misheard them, or the user may
        /// have changed their mind. What was really said isn't known.
        public var unexplained = false
    }

    /// The corrections in `edited`: runs of one to three words replaced by something that
    /// sounds alike. Rewordings, insertions and deletions are not corrections.
    public static func corrections(pasted: String, edited: String, threshold: Double = 0.5) -> [Mishearing] {
        edits(pasted: pasted, edited: edited, threshold: threshold).corrections
    }

    /// Asked of `isMisheardName` when one word alone was changed and sounds only roughly like
    /// the new one: "Chatspeak" → "Chargebee" is a fix, "lunes" → "martes" isn't.
    static let distantThreshold = 0.35

    /// - Parameter isMisheardName: whether `heard` is no real word and `meant` is a name or
    ///   jargon, which is worth more than how alike they are spelt.
    public static func edits(pasted: String, edited: String, threshold: Double = 0.5,
                             isMisheardName: (Mishearing) -> Bool = { _ in false }) -> Edits {
        let a = words(pasted), b = words(edited)
        guard holds(pasted: pasted, edited: edited) else { return Edits() }
        let pairs = matches(a, b)
        var edits = Edits()
        var places: [(words: Range<Int>, meant: String)] = []

        /// `anchored`: `meant` is all there is where `heard` was.
        func consider(_ heard: ArraySlice<String>, _ meant: ArraySlice<String>, anchored: Bool) {
            guard !heard.isEmpty, !meant.isEmpty else { return }
            guard heard.count <= 3, meant.count <= 3 else { return edits.unexplained = true }
            let correction = Mishearing(heard: heard.joined(separator: " "), meant: meant.joined(separator: " "))
            guard !isOnlyCapital(correction) else { return }
            // Musita may have written it drawn out itself, and the user taken it back.
            if isStretched(correction) || isStretched(Mishearing(heard: correction.meant, meant: correction.heard)) {
                // "Si" → "siiiii" is the same word; "Matías" → "Mathieuuu" isn't.
                if squeezed(correction.heard) != squeezed(correction.meant) { edits.unexplained = true }
                return
            }
            let similarity = SoundAlike.similarity(correction.heard, correction.meant)
            let onlyChange = anchored && heard.count == 1 && meant.count == 1 && pairs.count == a.count - 1
            guard similarity >= threshold
                || (onlyChange && similarity >= distantThreshold && isMisheardName(correction)) else {
                // "Pues nos" → "Nos": a word cut or added, and the capital that came with it.
                let before = heard.map { $0.lowercased() }, after = meant.map { $0.lowercased() }
                if matches(before, after).count < min(before.count, after.count) { edits.unexplained = true }
                return
            }
            if !edits.corrections.contains(correction) { edits.corrections.append(correction) }
            places.append((heard.indices, correction.meant))
        }

        /// At either end of the dictation, where other text may lie beyond it: the stretch of
        /// `side` that sounds most like `heard`.
        func considerEnd(_ heard: ArraySlice<String>, in side: ArraySlice<String>, fromEnd: Bool) {
            var winner = side.prefix(0), score = 0.0
            for length in max(1, heard.count - 1)...(heard.count + 1) where length <= side.count {
                let candidate = fromEnd ? side.suffix(length) : side.prefix(length)
                let similarity = SoundAlike.similarity(heard.joined(), candidate.joined())
                if similarity > score { (winner, score) = (candidate, similarity) }
            }
            // Nothing like it there: replaced, or deleted next to other text.
            if winner.isEmpty, !side.isEmpty { edits.unexplained = true }
            consider(heard, winner, anchored: side.count == 1)
        }

        if let first = pairs.first, first.0 > 0 {
            considerEnd(a[..<first.0], in: b[..<first.1], fromEnd: true)
        }
        for (left, right) in zip(pairs, pairs.dropFirst()) {
            consider(a[(left.0 + 1)..<right.0], b[(left.1 + 1)..<right.1], anchored: true)
        }
        if let last = pairs.last, last.0 < a.count - 1 {
            considerEnd(a[(last.0 + 1)...], in: b[(last.1 + 1)...], fromEnd: false)
        }
        if !places.isEmpty { edits.corrected = put(places, in: pasted) }
        return edits
    }

    /// The text with some runs of its `words`, given in order, replaced.
    private static func put(_ places: [(words: Range<Int>, meant: String)], in text: String) -> String {
        let ranges = wordRanges(text)
        var result = "", from = text.startIndex
        for place in places {
            result += text[from..<ranges[place.words.lowerBound].lowerBound] + place.meant
            from = ranges[place.words.upperBound - 1].upperBound
        }
        return result + text[from...]
    }

    /// "hola" → "Hola" is the start of a sentence, not a correction; "nasa" → "NASA" is one.
    private static func isOnlyCapital(_ correction: Mishearing) -> Bool {
        guard correction.heard != correction.meant,
              correction.heard.lowercased() == correction.meant.lowercased() else { return false }
        return correction.meant.dropFirst() == correction.heard.dropFirst()
    }

    /// The letters of a text without case or accents, each run of the same one written once.
    private static func squeezed(_ text: String) -> [Character] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter(\.isLetter)
            .reduce(into: []) { letters, letter in if letter != letters.last { letters.append(letter) } }
    }

    /// `meant` has a letter drawn out for emphasis ("siiiii", "nooo"): a way of writing, never
    /// a name. In capitals it has to be the word heard, as "IEEE" is spelt that way.
    static func isStretched(_ correction: Mishearing) -> Bool {
        func hasRun(_ text: String, where counts: (Character) -> Bool) -> Bool {
            var last: Character?, length = 0
            for letter in text.folding(options: .diacriticInsensitive, locale: nil) {
                length = letter == last ? length + 1 : 1
                last = letter
                if length == 3, counts(letter) { return true }
            }
            return false
        }
        return hasRun(correction.meant, where: \.isLowercase)
            || (hasRun(correction.meant.lowercased(), where: \.isLetter)
                && squeezed(correction.heard) == squeezed(correction.meant))
    }
}

/// How the user says a word the engine doesn't recognise yet: what it writes when they say it,
/// and what they mean. It is a note for training, never a replacement in the text by itself: the
/// engine learns it from the recordings, where the sound is. `NameCheck` takes it as a reason to
/// doubt, and changes the word only if a second engine hears the name there.
public struct LearnedPair: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable {
        /// To be trained on.
        case noted
        /// The user said not to learn this.
        case ignored
    }

    public var id = UUID()
    public var heard: String
    public var meant: String
    public var kind: Kind
    /// `heard` is a real word or name too (Matías / Mathieu), so a dictation that says it may
    /// be right. When it isn't (Javespot), it stands for `meant` wherever it was written.
    public var heardIsReal: Bool
    public var sightings = 1
    public var lastSeen = Date()
    /// The kept dictations where the user said it (`VoiceSample.id`), oldest first. Some may
    /// have been deleted since.
    public var recordings: [UUID] = []
    /// How the user's own model did with it the last time it was examined on recordings it hadn't
    /// been trained on; nil if it hasn't been.
    public var result: Exam.Tally?
    /// The engine that model is of; nil for Cohere Transcribe, which was once the only one.
    public var resultOf: TeachableEngine?
    /// How many sentences with it have been read aloud.
    public var practiced = 0

    /// The model in use gets it right every time.
    public var isLearned: Bool { result.map { $0.said > 0 && $0.found == $0.said } ?? false }

    /// As it is with `engine` in use: what another one has learned doesn't count.
    public func seen(with engine: TeachableEngine) -> LearnedPair {
        guard result != nil, resultOf ?? .cohere != engine else { return self }
        var pair = self
        pair.result = nil
        return pair
    }

    public init(heard: String, meant: String, kind: Kind = .noted, heardIsReal: Bool = false) {
        self.heard = heard
        self.meant = meant
        self.kind = kind
        self.heardIsReal = heardIsReal
    }

    /// Also reads the pairs of earlier versions, which waited to become text rules ("pending")
    /// or were chosen by context ("contested"): they are notes now.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try values.decode(String.self, forKey: .kind)
        id = try values.decode(UUID.self, forKey: .id)
        heard = try values.decode(String.self, forKey: .heard)
        meant = try values.decode(String.self, forKey: .meant)
        self.kind = Kind(rawValue: kind) ?? .noted
        heardIsReal = try values.decodeIfPresent(Bool.self, forKey: .heardIsReal) ?? (kind != "pending")
        sightings = try values.decode(Int.self, forKey: .sightings)
        lastSeen = try values.decode(Date.self, forKey: .lastSeen)
        recordings = try values.decodeIfPresent([UUID].self, forKey: .recordings) ?? []
        result = try values.decodeIfPresent(Exam.Tally.self, forKey: .result)
        resultOf = try values.decodeIfPresent(TeachableEngine.self, forKey: .resultOf)
        practiced = try values.decodeIfPresent(Int.self, forKey: .practiced) ?? 0
    }
}

/// The pronunciations noted from the user's edits, kept in a file only they can read.
public final class LearnedStore {
    public enum Outcome: Equatable {
        /// Not something to learn: an ordinary rewording or an accent.
        case nothing
        /// The user said not to learn it: its recordings aren't to be trained on.
        case ignored
        /// Noted for training, or seen once more.
        case noted(LearnedPair)
    }

    public private(set) var pairs: [LearnedPair] = []
    private let url: URL?

    /// - Parameter url: nil keeps it in memory only.
    public init(url: URL?) {
        self.url = url
        guard let url else { return }
        let saved: [LearnedPair] = SavedList.load(url, JSONDecoder())
        // Earlier versions also kept words drawn out for emphasis ("Si" → "siiiii").
        pairs = saved.filter { $0.kind == .ignored || !EditDiff.isStretched(Mishearing(heard: $0.heard, meant: $0.meant)) }
        if pairs.count < saved.count { save() }
    }

    /// What is noted, for another program than the app that keeps it: the file isn't touched.
    public static func peek(_ url: URL) -> [LearnedPair] { (try? SavedList.peek(url, JSONDecoder())) ?? [] }

    /// Takes note of how the user says a word.
    /// - Parameters:
    ///   - recordings: the kept dictations where they said it, if any.
    ///   - isWord: whether the spelling checker knows a word written exactly so, in any language.
    ///   - isOrdinary: whether a word is an everyday one: in the dictionary of the user's own
    ///     languages when written in lower case.
    ///   - guesses: the spelling checker's suggestions for a word, to tell an everyday word typed
    ///     without its accent ("sesion") from a name.
    public func record(_ correction: Mishearing, recordings: [UUID] = [],
                       isWord: (String) -> Bool, isOrdinary: (String) -> Bool,
                       guesses: (String) -> [String] = { _ in [] }, now: Date = Date()) -> Outcome {
        let heard = correction.heard, meant = correction.meant
        if let index = pairs.firstIndex(where: {
            $0.heard.compare(heard, options: .caseInsensitive) == .orderedSame && $0.meant == meant
        }) {
            guard pairs[index].kind != .ignored else { return .ignored }
            pairs[index].sightings += 1
            pairs[index].lastSeen = now
            // Whatever the exam said, the engine has just got it wrong.
            pairs[index].result = nil
            pairs[index].recordings += recordings.filter { !pairs[index].recordings.contains($0) }
            save()
            return .noted(pairs[index])
        }

        // "cuenta" → "cuentas", "esta" → "está": the user reworded or fixed grammar. Only
        // names and jargon are worth learning.
        if Self.isEveryday(meant, isOrdinary: isOrdinary, guesses: guesses) { return .nothing }

        var pair = LearnedPair(heard: heard, meant: meant,
                               heardIsReal: EditDiff.words(heard).allSatisfy(isWord) && !Self.isSplitName(correction))
        pair.lastSeen = now
        pair.recordings = recordings
        pairs.insert(pair, at: 0)
        save()
        return .noted(pair)
    }

    /// Every word an everyday one, or one typed without its accents ("sesion" for "sesión"):
    /// a typo is never a name to learn.
    static func isEveryday(_ text: String, isOrdinary: (String) -> Bool, guesses: (String) -> [String]) -> Bool {
        EditDiff.words(text).allSatisfy { isOrdinary($0) || lacksAccent($0, isOrdinary: isOrdinary, guesses: guesses) }
    }

    /// An everyday word typed without its accent.
    public static func lacksAccent(_ word: String, isOrdinary: (String) -> Bool, guesses: (String) -> [String]) -> Bool {
        !isOrdinary(word) && guesses(word).contains { guess in
            guess != word && isOrdinary(guess)
                && guess.compare(word, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    /// A name the model broke into ordinary words: "clean pick" or "CleanPick" for Klinpig,
    /// "charge bee" for Chargebee. Each word is real, but the phrase is never what the user
    /// meant elsewhere, so it counts as a non-word.
    static func isSplitName(_ correction: Mishearing) -> Bool {
        let heard = EditDiff.words(correction.heard)
        if heard.count > EditDiff.words(correction.meant).count { return true }
        // Capitals inside a word ("CleanPick") join words the spelling checker reads apart.
        return heard.contains { word in zip(word, word.dropFirst()).contains { $0.isLowercase && $1.isUppercase } }
    }

    /// Puts the pairs back as they were, when the user says not to learn what was just recorded.
    public func restore(_ earlier: [LearnedPair]) {
        pairs = earlier
        save()
    }

    /// One more sentence with the word was read aloud, and kept in this recording.
    public func practiced(id: UUID, recording: UUID) {
        guard let index = pairs.firstIndex(where: { $0.id == id }) else { return }
        pairs[index].practiced += 1
        pairs[index].recordings.append(recording)
        save()
    }

    /// Takes note of how the model now in use did with each name. One that wasn't said in the
    /// exam stays as it was.
    public func examined(_ results: [(name: String, tally: Exam.Tally)], of engine: TeachableEngine) {
        for (name, tally) in results where tally.said > 0 {
            for index in pairs.indices where Exam.words(pairs[index].meant) == Exam.words(name) {
                pairs[index].result = tally
                pairs[index].resultOf = engine
            }
        }
        save()
    }

    /// The engine's original model is back: nothing is learned.
    public func unlearned(by engine: TeachableEngine) {
        let learned = pairs.indices.filter { pairs[$0].seen(with: engine).result != nil }
        guard !learned.isEmpty else { return }
        for index in learned { pairs[index].result = nil }
        save()
    }

    /// Stops learning a pair. The caller keeps its recordings out of training.
    public func ignore(id: UUID) {
        guard let index = pairs.firstIndex(where: { $0.id == id }) else { return }
        pairs[index].kind = .ignored
        save()
    }

    private func save() {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(pairs) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

extension String {
    /// The sentence around a range with the range blanked out, for asking which word goes there.
    public func sentence(blanking range: Range<String.Index>) -> String {
        let ends: Set<Character> = [".", "!", "?", "\n", "…"]
        let start = self[..<range.lowerBound].lastIndex(where: ends.contains).map { index(after: $0) } ?? startIndex
        let end = self[range.upperBound...].firstIndex(where: ends.contains).map { index(after: $0) } ?? endIndex
        return (self[start..<range.lowerBound] + "___" + self[range.upperBound..<end])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
