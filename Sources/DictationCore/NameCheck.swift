import Foundation

/// Puts right the names the main engine misheard, with a second engine that can be told which
/// names to expect (Whisper) as a witness.
///
/// Told a list of names, that engine finds most of them, but it also hears them where an
/// everyday word was said. So it only settles doubts: a stretch of the text that looks like one
/// of the names and either isn't a word, or is what the user has already fixed into that name by
/// hand. It becomes the name only if the second engine wrote the name in that very place. The
/// rest of the second engine's text isn't used. Nothing here depends on the language.
public struct NameCheck {
    /// Words of the text, by position, that may be a misheard `name`.
    public struct Doubt: Hashable {
        public let name: String
        public let words: Range<Int>
    }

    /// How much a stretch must sound like a name to be taken for it (`SoundAlike`).
    static let likeness = 0.5

    private struct Name {
        let text: String
        /// The words it is written with, as `folded` leaves them.
        let words: [String]
        let sound: [Character]
        /// What the main engine wrote for it, in texts the user fixed.
        var misheard: Set<String> = []
    }

    private let names: [Name]

    /// - Parameters:
    ///   - vocabulary: the names in the user's dictionary.
    ///   - learned: the words the user fixed by hand; what they meant counts as a name too.
    public init(vocabulary: [String], learned: [LearnedPair]) {
        let noted = learned.filter { $0.kind == .noted }
        var names: [Name] = []
        for text in vocabulary + noted.map(\.meant) {
            let words = Self.split(text).map(Self.folded).filter { !$0.isEmpty }
            guard !words.isEmpty, !names.contains(where: { $0.words == words }) else { continue }
            names.append(Name(text: text, words: words, sound: SoundAlike.key(text)))
        }
        for pair in noted {
            let words = Self.split(pair.meant).map(Self.folded).filter { !$0.isEmpty }
            guard let index = names.firstIndex(where: { $0.words == words }) else { continue }
            names[index].misheard.insert(Self.folded(pair.heard))
        }
        self.names = names
    }

    /// What to tell the second engine to expect.
    public var vocabulary: [String] { names.map(\.text) }

    /// The stretches of `text` worth asking the second engine about.
    /// - Parameter isWord: whether a word, written exactly so, is one in some language.
    public func doubts(in text: String, isWord: (String) -> Bool) -> [Doubt] {
        let words = Self.split(text), folds = words.map(Self.folded)
        var known: [String: Bool] = [:]
        func isKnown(_ word: String) -> Bool {
            if let answer = known[word] { return answer }
            let answer = isWord(word)
            known[word] = answer
            return answer
        }
        return names.flatMap { name in
            Self.stretches(of: name, in: words.indices).compactMap { stretch in
                let written = folds[stretch].joined()
                guard !written.isEmpty, folds[stretch].filter({ !$0.isEmpty }) != name.words else { return nil }
                guard name.misheard.contains(written)
                        || SoundAlike.similarity(SoundAlike.key(written), name.sound) >= Self.likeness
                        && !EditDiff.words(words[stretch].joined(separator: " ")).allSatisfy(isKnown) else { return nil }
                return Doubt(name: name.text, words: stretch)
            }
        }
    }

    /// `text` with the doubts put right that the second engine settles.
    /// - Parameter second: what the second engine wrote for the same audio, told the `vocabulary`.
    public func settle(_ doubts: [Doubt], in text: String, second: String) -> String {
        let words = Self.split(text), folds = words.map(Self.folded), other = Self.split(second).map(Self.folded)
        guard !doubts.isEmpty, !other.isEmpty else { return text }
        let pairs = Self.pairs(folds, other)
        var fixes: [(words: Range<Int>, name: String)] = []
        // The longest first: "Acme Master" before "Acme".
        for name in names.sorted(by: { $0.sound.count > $1.sound.count }) where other.count >= name.words.count {
            for start in 0...(other.count - name.words.count) where Array(other[start..<(start + name.words.count)]) == name.words {
                // Where the name is in `text`: between the words around it that both engines wrote.
                let from = pairs.last { $0.1 < start }.map { $0.0 + 1 } ?? 0
                let to = pairs.first { $0.1 >= start + name.words.count }?.0 ?? words.count
                guard from < to else { continue }
                let closest = Self.stretches(of: name, in: from..<to).map { stretch -> (words: Range<Int>, likeness: Double) in
                    let written = folds[stretch].joined()
                    return (stretch, name.misheard.contains(written) ? 1 : SoundAlike.similarity(SoundAlike.key(written), name.sound))
                }.max { ($0.likeness, -$0.words.count) < ($1.likeness, -$1.words.count) }
                guard let closest, doubts.contains(Doubt(name: name.text, words: closest.words)),
                      !fixes.contains(where: { $0.words.overlaps(closest.words) }) else { continue }
                fixes.append((closest.words, name.text))
            }
        }
        guard !fixes.isEmpty else { return text }
        var out = words
        for fix in fixes.sorted(by: { $0.words.lowerBound > $1.words.lowerBound }) {
            let isMark = { (character: Character) in !character.isLetter && !character.isNumber }
            let before = words[fix.words.lowerBound].prefix(while: isMark)
            let after = String(words[fix.words.upperBound - 1].reversed().prefix(while: isMark).reversed())
            out.replaceSubrange(fix.words, with: [before + fix.name + after])
        }
        return out.joined(separator: " ")
    }

    /// Runs of words a name may have been heard as: up to two words more than it has.
    private static func stretches(of name: Name, in range: Range<Int>) -> [Range<Int>] {
        range.flatMap { start in
            (1...(name.words.count + 2)).compactMap { start + $0 <= range.upperBound ? start..<(start + $0) : nil }
        }
    }

    private static func split(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    private static func folded(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
    }

    /// Positions of the words both texts share, in order.
    private static func pairs(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        var gone = Set<Int>(), new = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case let .remove(offset, _, _): gone.insert(offset)
            case let .insert(offset, _, _): new.insert(offset)
            }
        }
        return Array(zip(a.indices.filter { !gone.contains($0) }, b.indices.filter { !new.contains($0) }))
    }
}
