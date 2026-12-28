import Foundation

/// The dictations pasted into one text field, followed while the user may still fix them by
/// hand. A message is often several dictations and is checked over once, before it is sent, so
/// every dictation in the field is kept until the watch ends, not only the last one.
public struct EditWatch {
    public struct Dictation {
        /// Which kept recording it is, if its voice was kept for training.
        public let id: UUID?
        public let pasted: String
        /// What the engine wrote, before the dictionary and the names on screen changed it.
        public let heard: String?
        /// The last reading of the field that still held this dictation.
        public fileprivate(set) var lastGood: String?
        public fileprivate(set) var holds = false
        /// Return was pressed on the last good reading: it is what the user meant to send.
        fileprivate var sent = false
        private let isMisheardName: (Mishearing) -> Bool

        /// `isMisheardName`: see `EditDiff.edits`.
        public init(id: UUID? = nil, pasted: String, heard: String? = nil,
                    isMisheardName: @escaping (Mishearing) -> Bool = { _ in false }) {
            self.id = id
            self.pasted = pasted
            self.heard = heard
            self.isMisheardName = isMisheardName
        }

        /// What the user changed in it.
        public var edits: EditDiff.Edits {
            guard let lastGood else { return .init() }
            var edits = EditDiff.edits(pasted: pasted, edited: lastGood, isMisheardName: isMisheardName)
            // It left the field without Return: the user may have been deleting it, and the
            // last reading caught a word half gone ("Matías" → "Mat").
            if !holds, !sent, edits.corrections.contains(where: Self.isCutShort) {
                edits.corrections.removeAll(where: Self.isCutShort)
                edits.corrected = nil  // it has the half word in it
                edits.unexplained = true
            }
            return edits
        }

        /// `meant` is `heard` with letters missing at one end, and nothing else.
        private static func isCutShort(_ fix: Mishearing) -> Bool {
            let heard = fix.heard.lowercased(), meant = fix.meant.lowercased()
            return meant.count < heard.count && (heard.hasPrefix(meant) || heard.hasSuffix(meant))
        }
    }

    /// Dictations followed at once; past this the oldest is let go.
    public static let most = 12
    /// Fields longer than this are read only around each dictation.
    static let wholeFieldLimit = 6_000

    public private(set) var dictations: [Dictation] = []

    public init() {}

    public var isEmpty: Bool { dictations.isEmpty }

    /// Follows one more dictation; gives back the oldest if there are too many.
    public mutating func add(_ dictation: Dictation) -> Dictation? {
        dictations.append(dictation)
        return dictations.count > Self.most ? dictations.removeFirst() : nil
    }

    /// Takes a reading of the field. Says whether any of the dictations is still in it.
    @discardableResult
    public mutating func observe(_ value: String) -> Bool {
        for index in dictations.indices {
            let near = Self.neighbourhood(of: dictations[index].pasted, in: value)
            dictations[index].holds = EditDiff.holds(pasted: dictations[index].pasted, edited: near)
            if dictations[index].holds {
                dictations[index].lastGood = near
                dictations[index].sent = false  // a Return before this only started a new line
            }
        }
        return dictations.contains { $0.holds }
    }

    /// Return is on its way to the app, and the field was just read.
    public mutating func returnPressed() {
        for index in dictations.indices where dictations[index].holds { dictations[index].sent = true }
    }

    /// A word the engine didn't recognise, and the kept dictations where the user said it.
    public struct Finding: Equatable {
        public let fix: Mishearing
        public fileprivate(set) var recordings: [UUID]
    }

    /// What the engine misheard in these dictations, each word once.
    public static func findings(in dictations: [Dictation]) -> [Finding] {
        var findings: [Finding] = []
        for dictation in dictations {
            let edits = dictation.edits
            // A recording with other changes isn't trained on: what was said isn't known.
            let recordings = edits.unexplained ? [] : [dictation.id].compactMap { $0 }
            for fix in edits.corrections {
                // The engine had it right and Musita changed it: nothing to teach the engine.
                if let heard = dictation.heard, contains(fix.meant, in: heard) { continue }
                if let index = findings.firstIndex(where: { $0.fix == fix }) {
                    findings[index].recordings += recordings
                } else {
                    findings.append(Finding(fix: fix, recordings: recordings))
                }
            }
        }
        return findings
    }

    /// In a long document, the part around the dictation: found by the words that survive.
    static func neighbourhood(of pasted: String, in value: String) -> String {
        guard value.count > wholeFieldLimit else { return value }
        let words = EditDiff.words(pasted)
        // Any run of three words of the dictation that is still there says where it is.
        for start in stride(from: 0, to: max(1, words.count - 2), by: 1) {
            let probe = words[start..<min(start + 3, words.count)].joined(separator: " ")
            guard let hit = value.range(of: probe, options: .backwards) else { continue }
            let reach = pasted.count * 2 + 400
            let from = value.index(hit.lowerBound, offsetBy: -reach, limitedBy: value.startIndex) ?? value.startIndex
            let to = value.index(hit.upperBound, offsetBy: reach, limitedBy: value.endIndex) ?? value.endIndex
            return String(value[from..<to])
        }
        return ""
    }

    /// `words` in `text` as whole words, written just so.
    static func contains(_ words: String, in text: String) -> Bool {
        let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: words) + #"(?![\p{L}\p{N}])"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}
