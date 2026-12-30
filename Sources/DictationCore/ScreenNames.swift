import Foundation

/// The names written around the field a dictation goes to, and how they are spelt there. The
/// same name has several spellings ("Mathieu", "Matthieu") and no recording tells which: the
/// conversation being answered does.
///
/// It changes a word only when there is a reason to doubt it: it sounds just like a name there,
/// the user has corrected it to that name before, or it is no word at all and is close to one.
/// A real name that merely resembles another (Carla / Carlos) is left alone.
public struct ScreenNames {
    /// How a name is written, and how many times.
    private struct Spelling {
        var text: String
        let folded: String
        let sound: [Character]
        var count = 1
    }

    /// One list for each text, in the same order.
    private let places: [[Spelling]]
    /// How many of them, from the first, are the conversation: up to the first with more in it
    /// than the buttons around the field.
    private let near: Int

    /// How much a word that is none must sound like a name to be taken for it.
    static let likeness = 0.75
    /// The same for the letters of two words that sound the same: `SoundAlike` is crude enough
    /// to give "Jan" and "Chan" one sound.
    static let sameLetters = 0.6
    /// The least a conversation has, in characters.
    static let conversation = 500

    /// - Parameter texts: what is written around the field, nearest first: the conversation, then
    ///   what is beside it. The first that has the name decides how it is spelt.
    public init(_ texts: [String]) {
        near = texts.firstIndex { $0.count >= Self.conversation }.map { $0 + 1 } ?? texts.count
        places = texts.map { text in
            var spellings: [Spelling] = [], index: [String: Int] = [:]
            for range in Self.words(in: text) where text[range].first?.isUppercase == true {
                let word = String(text[range]), folded = Self.folded(word)
                if let known = index[folded] {
                    spellings[known].count += 1
                    // "Tadjo" rather than "TADJO", if it is ever written so.
                    if Self.isShouted(spellings[known].text), !Self.isShouted(word) { spellings[known].text = word }
                } else {
                    index[folded] = spellings.count
                    spellings.append(Spelling(text: word, folded: folded, sound: SoundAlike.key(word)))
                }
            }
            return spellings
        }
    }

    /// `text` with its names spelt as they are around the field, and how many changed.
    /// - Parameters:
    ///   - learned: the words the user has fixed by hand.
    ///   - known: the names in the user's dictionary, right as they are unless spelt otherwise there.
    ///   - isWord: whether a word, written exactly so, is one in some language.
    ///   - isOrdinary: whether it is an everyday word of the user's languages.
    public func spell(_ text: String, learned: [LearnedPair], known: [String],
                      isWord: (String) -> Bool, isOrdinary: (String) -> Bool) -> (text: String, changed: Int) {
        guard places.contains(where: { !$0.isEmpty }) else { return (text, 0) }
        let noted = learned.filter { $0.kind == .noted }
        let names = Set((known + noted.map(\.meant)).map(Self.folded))
        var out = "", changed = 0, end = text.startIndex
        for range in Self.words(in: text) {
            let word = String(text[range])
            guard let name = name(for: word, noted: noted, names: names, isWord: isWord, isOrdinary: isOrdinary) else { continue }
            out += text[end..<range.lowerBound] + (Self.isShouted(name) && !Self.isShouted(word) ? name.capitalized : name)
            end = range.upperBound
            changed += 1
        }
        out += text[end...]
        return (out, changed)
    }

    /// How `word` is to be written, or nil to leave it.
    private func name(for word: String, noted: [LearnedPair], names: Set<String>,
                      isWord: (String) -> Bool, isOrdinary: (String) -> Bool) -> String? {
        // Drawn out for emphasis ("Españaaaa"): as it was said.
        if EditDiff.isStretched(Mishearing(heard: "", meant: word)) { return nil }
        let folded = Self.folded(word), sound = SoundAlike.key(word), isCapital = word.first?.isUppercase == true

        // The same sound. The spelling used most wins: an earlier dictation may have left the
        // wrong one in the conversation.
        for place in places {
            let own = place.first { $0.folded == folded }?.count ?? 0
            let other = place.filter { $0.folded != folded && Self.soundsTheSame($0, sound, folded) }
                .max { $0.count < $1.count }
            guard own > 0 || other != nil else { continue }
            guard let other, other.count > own else { return nil }
            return (isCapital || !isWord(word)) && !isOrdinary(word) && !isOrdinary(other.text) ? other.text : nil
        }

        // What the user has corrected before, if what they meant is there. A real word (Matías,
        // corrected to Mathieu) may be right this time: only if the conversation has the name.
        if isCapital {
            for pair in noted where Self.folded(pair.heard) == folded {
                let meant = Self.folded(pair.meant), key = SoundAlike.key(pair.meant)
                for place in places.prefix(pair.heardIsReal ? near : places.count) {
                    if let there = place.filter({ $0.folded == meant || Self.soundsTheSame($0, key, meant) })
                        .max(by: { $0.count < $1.count }) { return there.text }
                }
            }
        }

        // No word at all.
        guard word.count > 3, !names.contains(folded), !isWord(word), !isOrdinary(word) else { return nil }
        for place in places {
            let close = place.filter { $0.text.count > 3 }
                .map { (name: $0.text, likeness: SoundAlike.similarity($0.sound, sound)) }
                .filter { $0.likeness >= Self.likeness && !isOrdinary($0.name) }
                .max { $0.likeness < $1.likeness }
            if let close { return close.name }
        }
        return nil
    }

    private static func soundsTheSame(_ spelling: Spelling, _ sound: [Character], _ folded: String) -> Bool {
        spelling.sound == sound && SoundAlike.similarity(Array(spelling.folded), Array(folded)) >= sameLetters
    }

    /// Case and accents aside: they aren't what tells one spelling from another, and people drop
    /// them when they type.
    private static func folded(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    private static func isShouted(_ word: String) -> Bool { word.count > 1 && !word.contains(where: \.isLowercase) }

    /// The words of three letters or more, leaving out addresses and file names.
    private static func words(in text: String) -> [Range<String.Index>] {
        text.split(whereSeparator: \.isWhitespace).flatMap { chunk -> [Range<String.Index>] in
            if chunk.contains(where: { "@/\\_".contains($0) }) { return [] }
            let inner = chunk.trimmingCharacters(in: .punctuationCharacters)
            if inner.contains("."), !inner.contains("..") { return [] }
            return chunk.split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 }.map { $0.startIndex..<$0.endIndex }
        }
    }
}
