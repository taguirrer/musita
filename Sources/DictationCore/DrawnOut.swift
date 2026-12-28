import Accelerate
import Foundation

/// A word and when it was said, in seconds from the start of the audio the engine was given.
public struct TimedWord: Equatable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// Writes a vowel the user drew out as it sounded: "sí" held for a second becomes "siiiii".
///
/// Speech models write "sí" however long it lasts, so this listens to the audio itself: a held
/// vowel is a voiced sound whose spectrum hardly changes for far longer than any vowel of
/// ordinary speech. The engine's word times say which word it fell in. What is found is kept
/// apart from the text (`Stretch`) and written into it last, so the dictionary, the snippets
/// and the language model all see the word as it is spelt.
public enum DrawnOut {
    /// A held sound, in seconds.
    public struct Sound: Equatable {
        public let start: Double
        public let seconds: Double
        /// How far it is from sounding like each vowel, 0 being just like it.
        let distances: [Character: Double]

        init(start: Double, seconds: Double, distances: [Character: Double] = [:]) {
            self.start = start
            self.seconds = seconds
            self.distances = distances
        }
    }

    /// A word with a vowel drawn out.
    public struct Stretch: Equatable, Sendable {
        /// The word as the engine wrote it, without punctuation.
        public let word: String
        /// Which one, when the text has it several times (0 = the first).
        public var occurrence: Int
        /// The letter drawn out, counted from the start of the word.
        public let letter: Int
        /// How many times it is written.
        public let count: Int

        public init(word: String, occurrence: Int, letter: Int, count: Int) {
            self.word = word
            self.occurrence = occurrence
            self.letter = letter
            self.count = count
        }
    }

    /// A vowel held at least this long was drawn out. In forty minutes of ordinary read Spanish
    /// and English hardly any sound lasts as long (see "Drawn-out vowels" in docs/design.md).
    public static let shortest = 0.7
    /// How much the sound may change and still be the same vowel. A voice moves its pitch and
    /// loudness while it holds one: a tighter limit misses half of those.
    private static let steadiness: Float = 1.25

    /// Enough for a word people do draw out ("sí", "no", "hola", "please"): hearing one held is
    /// no surprise, so it takes less to believe it.
    static let shortestExpressive = 0.5
    static let expressive: Set<String> = [
        "si", "no", "hola", "adios", "vale", "bueno", "buena", "buenas", "buenos", "buenisimo", "buenisima", "gracias", "venga", "porfa",
        "favor", "muy", "mucho", "mucha", "muchas", "muchos", "muchisimo", "muchisimas", "tanto", "tan", "nada", "todo", "nunca", "siempre",
        "guapa", "guapo", "guay", "genial", "increible", "brutal", "tio", "tia", "madre", "dios", "jo", "ay", "uy", "oye", "claro",
        "super", "largo", "larga", "lento", "amor", "quiero", "ole", "ya", "hey", "wow", "yes", "yeah", "yay", "so", "very", "really", "please",
        "hello", "hi", "bye", "love", "nice", "cool", "long", "never", "way", "oh", "ah", "oui", "ciao", "ja", "nein", "sim", "adeu", "molt",
    ]

    /// Words people hold while they think of the next one ("que…", "the…"): that is
    /// hesitation, not emphasis.
    static let hesitations: Set<String> = [
        "que", "de", "del", "la", "el", "lo", "los", "las", "un", "una", "y", "e", "o", "u", "a", "al", "en", "con", "por", "para",
        "pues", "este", "esto", "como", "entonces", "se", "me", "te", "le", "su", "mi", "tu", "es",
        "the", "and", "of", "to", "in", "is", "an", "or", "for", "with", "that", "um", "uh", "er",
        "i", "per", "amb", "els", "les", "et", "le", "des", "du", "und", "der", "die", "das", "il", "di", "e", "do", "da", "os", "as",
    ]

    // MARK: Listening

    private static let hop = Audio.sampleRate / 100  // 10 ms
    private static let window = 400                  // 25 ms
    private static let fftSize = 1024
    private static let bands = 24

    /// The held vowels of a recording, at least `shortest` long.
    public static func sounds(in samples: [Float], shortest: Double = shortest) -> [Sound] {
        let needed = Int(shortest * 100)
        guard samples.count >= window + needed * hop else { return [] }
        let count = 1 + (samples.count - window) / hop
        let (shapes, spectra, voiced) = analyse(samples, frames: count)

        var found: [Sound] = []
        var start = 0
        while start < count {
            guard voiced[start] else { start += 1; continue }
            // Grows while each frame looks like the average of the ones before it.
            var sum = shapes[start], length = 1
            while start + length < count, voiced[start + length] {
                let next = shapes[start + length]
                var distance: Float = 0
                for band in 0..<bands {
                    let gap = next[band] - sum[band] / Float(length)
                    distance += gap * gap
                }
                guard (distance / Float(bands)).squareRoot() < steadiness else { break }
                for band in 0..<bands { sum[band] += next[band] }
                length += 1
            }
            if length >= needed {
                // The middle of it: the ends lean towards the letters next to it.
                let middle = spectra[start + length / 4..<start + length - length / 4]
                let average = middle.reduce(into: [Float](repeating: 0, count: Formants.bins)) { sum, spectrum in
                    for bin in sum.indices { sum[bin] += spectrum[bin] }
                }
                found.append(Sound(start: Double(start) / 100, seconds: Double(length) / 100,
                                   distances: Formants.distances(average)))
                start += length
            } else {
                start += 1
            }
        }
        return found
    }

    /// For each frame, the shape of its spectrum (log energy in bands, loudness taken out,
    /// smoothed over a tenth of a second), the spectrum itself up to 5 kHz, and whether it is
    /// a loud voiced sound.
    private static func analyse(_ samples: [Float], frames: Int) -> (shapes: [[Float]], spectra: [[Float]], voiced: [Bool]) {
        guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD) else {
            return (Array(repeating: [], count: frames), Array(repeating: [], count: frames), Array(repeating: false, count: frames))
        }
        defer { vDSP_DFT_DestroySetup(setup) }
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: window, isHalfWindow: false)
        // 150 Hz to 5 kHz, evenly spaced to the ear.
        let edges = (0...bands).map { Int(150 * pow(5000.0 / 150, Double($0) / Double(bands)) / Double(Audio.sampleRate) * Double(fftSize)) }
        let zeros = [Float](repeating: 0, count: fftSize)
        var real = zeros, imaginary = zeros, outReal = zeros, outImaginary = zeros
        var raw: [[Float]] = [], spectra: [[Float]] = [], levels: [Float] = [], periodic: [Bool] = []
        for frame in 0..<frames {
            let start = frame * hop
            for index in 0..<window { real[index] = samples[start + index] * hann[index] }
            for index in window..<fftSize { real[index] = 0 }
            vDSP_DFT_Execute(setup, real, imaginary, &outReal, &outImaginary)
            var power = zeros
            for index in 0..<fftSize { power[index] = outReal[index] * outReal[index] + outImaginary[index] * outImaginary[index] }
            var shape = [Float](repeating: 0, count: bands)
            for band in 0..<bands {
                var energy: Float = 0
                for bin in edges[band]...edges[band + 1] { energy += power[bin] }
                shape[band] = log(energy + 1e-6)
            }
            let mean = shape.reduce(0, +) / Float(bands)
            raw.append(shape.map { $0 - mean })
            spectra.append(Array(power[..<Formants.bins]))
            levels.append(Audio.rms(samples[start..<start + window]))
            // The spectrum's own spectrum is the autocorrelation: a voice repeats itself every
            // 2.5 to 12.5 ms (80 to 400 Hz), noise doesn't.
            vDSP_DFT_Execute(setup, power, imaginary, &outReal, &outImaginary)
            let peak = outReal[40...200].max() ?? 0
            periodic.append(outReal[0] > 0 && peak > 0.35 * outReal[0])
        }
        let sorted = levels.sorted()
        let floor = max(0.12 * sorted[sorted.count * 95 / 100], 0.004)
        var shapes: [[Float]] = []
        shapes.reserveCapacity(frames)
        for frame in 0..<frames {
            let near = max(0, frame - 5)...min(frames - 1, frame + 5)
            var smooth = [Float](repeating: 0, count: bands)
            for other in near { for band in 0..<bands { smooth[band] += raw[other][band] } }
            shapes.append(smooth.map { $0 / Float(near.count) })
        }
        return (shapes, spectra, (0..<frames).map { levels[$0] >= floor && periodic[$0] })
    }

    // MARK: Finding the word

    /// The words of `words` whose vowels were drawn out in `samples`, in order.
    public static func stretches(in samples: [Float], words: [TimedWord]) -> [Stretch] {
        words.isEmpty ? [] : stretches(sounds(in: samples, shortest: shortestExpressive), words: words)
    }

    /// The engine's times are off by a tenth of a second or two, Whisper's by more, so the word
    /// is the one near the sound with a vowel that sounds like it, not simply the one under it.
    static func stretches(_ sounds: [Sound], words: [TimedWord]) -> [Stretch] {
        guard !words.isEmpty else { return [] }
        let bare = words.map { trimmed($0.text) }
        var found: [Int: (letter: Int, seconds: Double)] = [:]
        for sound in sounds {
            // The last word begun by the time the sound starts. The end the engine gives a word
            // is no use: it often puts it well before the vowel is over.
            let under = words.lastIndex { $0.start <= sound.start + 0.05 } ?? 0
            var best: (word: Int, letter: Int, cost: Double)?
            var hesitation = Double.infinity
            for index in max(0, under - 1)...min(words.count - 1, under + 1) {
                for (letter, vowel, offset) in vowels(of: bare[index]) {
                    let late = abs(sound.start - words[index].start - offset)
                    guard late < farthest else { continue }
                    let cost = (sound.distances[vowel] ?? 0) + late * 2
                    if hesitations.contains(bare[index].lowercased()) {
                        hesitation = min(hesitation, cost)
                        continue
                    }
                    // On a tie the later one: vowels are drawn out at the end more than anywhere.
                    if cost <= best?.cost ?? unlike { best = (index, letter, cost) }
                }
            }
            // Nothing near sounds like it (a hum, music, a word the engine left out), or it may
            // as well be a "que…" next to it.
            guard let best, best.cost + 0.2 < hesitation,
                  sound.seconds >= (expressive.contains(plain(bare[best.word])) ? shortestExpressive : shortest),
                  sound.seconds > found[best.word]?.seconds ?? 0 else { continue }
            found[best.word] = (best.letter, sound.seconds)
        }
        return found.keys.sorted().map { index in
            Stretch(word: bare[index], occurrence: bare[..<index].filter { same($0, bare[index]) }.count,
                    letter: found[index]!.letter, count: letters(for: found[index]!.seconds))
        }
    }

    /// Further than this from where a vowel should be, in seconds, the sound isn't it.
    private static let farthest = 0.6
    /// A match worse than this is none.
    private static let unlike = 1.5

    /// Three letters for a vowel just drawn out, one more for each fifth of a second, up to ten.
    static func letters(for seconds: Double) -> Int {
        min(10, 3 + max(0, Int((seconds - shortestExpressive) / 0.2)))
    }

    /// The vowels of a word: their place in it, which they are, and how long after the word
    /// starts they come, at some 70 ms a letter. None for an acronym or a word with a figure.
    static func vowels(of word: String) -> [(letter: Int, vowel: Character, offset: Double)] {
        let letters = Array(word)
        guard letters.allSatisfy(\.isLetter), !letters.dropFirst().contains(where: \.isUppercase) else { return [] }
        let plain = letters.map(Self.plain)
        var spoken = 0.0
        var found: [(letter: Int, vowel: Character, offset: Double)] = []
        for (index, letter) in plain.enumerated() {
            let next = index + 1 < plain.count ? plain[index + 1] : " "
            let previous = index > 0 ? plain[index - 1] : " "
            // Silent in "hola", "que", "guitarra".
            let silent = letter == "h" && previous != "c"
                || letter == "u" && (previous == "q" || previous == "g") && (next == "e" || next == "i")
            guard !silent else { continue }
            if "aeiou".contains(letter) { found.append((index, letter, spoken)) }
            // "muy", "hey"; not "ya".
            if letter == "y", index == plain.count - 1, index > 0 { found.append((index, "i", spoken)) }
            spoken += 0.07
        }
        return found
    }

    // MARK: Writing it

    /// `text` with the vowels of `stretches` written as many times as they sounded. A word that
    /// is no longer in the text (corrected, or restyled away) is left out.
    public static func apply(_ stretches: [Stretch], to text: String) -> String {
        guard !stretches.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"\p{L}[\p{L}\p{M}]*"#) else { return text }
        let found = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
        var changes: [(Range<String.Index>, String)] = []
        for stretch in stretches {
            let twins = found.filter { same(String(text[$0]), stretch.word) }
            guard stretch.occurrence < twins.count else { continue }
            let range = twins[stretch.occurrence]
            var letters = Array(String(text[range]))
            guard stretch.letter < letters.count else { continue }
            // "sí" is written "siiiii": nobody types the accent five times.
            let letter = letters[stretch.letter]
            let base = letter.isUppercase ? Character(Self.plain(letter).uppercased()) : Self.plain(letter)
            letters.replaceSubrange(stretch.letter...stretch.letter,
                                    with: [base] + Array(repeating: Self.plain(letter), count: max(0, stretch.count - 1)))
            changes.append((range, String(letters)))
        }
        var out = text
        for (range, word) in changes.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) { out.replaceSubrange(range, with: word) }
        return out
    }

    /// `stretches` of a later piece of the same dictation, counting the words of the text before it.
    public static func shifted(_ stretches: [Stretch], after text: String) -> [Stretch] {
        guard !stretches.isEmpty else { return [] }
        let before = text.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return stretches.map { stretch in
            var moved = stretch
            moved.occurrence += before.filter { same($0, stretch.word) }.count
            return moved
        }
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }

    private static func trimmed(_ word: String) -> String {
        word.trimmingCharacters(in: CharacterSet.letters.inverted)
    }

    private static func plain(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// Lower case and without its accent; "ñ" and the like never get here as vowels.
    private static func plain(_ letter: Character) -> Character {
        String(letter).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).first ?? letter
    }
}

/// Tells vowels apart by their formants, the two lowest resonances of the mouth: the first is
/// higher the more open it is, the second the further forward the tongue.
enum Formants {
    /// Of a 1024-point spectrum at 16 kHz: up to 5 kHz.
    static let bins = 320
    private static let hertz = Double(Audio.sampleRate) / 1024
    private static let order = 10
    /// Between a man's and a woman's, in hertz.
    private static let vowels: [Character: (Double, Double)] = [
        "i": (300, 2300), "e": (470, 2000), "a": (750, 1350), "o": (490, 950), "u": (330, 750),
    ]

    /// How far a sound with this power spectrum is from each vowel.
    static func distances(_ power: [Float]) -> [Character: Double] {
        let peaks = Array(resonances(power).filter { $0 > 180 }.prefix(3))
        guard !peaks.isEmpty else { return [:] }
        return vowels.mapValues { first, second in
            var best = Double.infinity
            for low in peaks.indices {
                for high in low..<peaks.count {
                    let gap = hypot(log(peaks[low] / first), log(peaks[high] / second))
                    // "o" and "u" can show both as one peak, and a stray peak can come before or
                    // between them, but the first two are likelier.
                    best = min(best, gap + 0.3 * Double(low + (high == low ? 1 : high - low - 1)))
                }
            }
            return best
        }
    }

    /// The peaks of the spectrum's envelope, in hertz, by linear prediction.
    private static func resonances(_ power: [Float]) -> [Double] {
        let angles = (0..<bins).map { Double.pi * Double($0) / Double(bins) }
        var correlation = (0...order).map { lag in
            // Highs lifted, as a voice loses them.
            zip(power, angles).reduce(0.0) { $0 + Double($1.0) * (1.9409 - 1.94 * cos($1.1)) * cos($1.1 * Double(lag)) }
        }
        guard correlation[0] > 0 else { return [] }
        correlation[0] *= 1.0001
        var filter = [1.0] + [Double](repeating: 0, count: order), error = correlation[0]
        for step in 1...order {
            var sum = correlation[step]
            for index in 1..<step { sum += filter[index] * correlation[step - index] }
            let reflection = -sum / error, before = filter
            for index in 1..<step { filter[index] = before[index] + reflection * before[step - index] }
            filter[step] = reflection
            error *= 1 - reflection * reflection
        }
        let envelope = angles.map { angle -> Double in
            var real = 0.0, imaginary = 0.0
            for (index, weight) in filter.enumerated() {
                real += weight * cos(angle * Double(index))
                imaginary -= weight * sin(angle * Double(index))
            }
            return 1 / (real * real + imaginary * imaginary)
        }
        return (1..<bins - 1).filter { envelope[$0] > envelope[$0 - 1] && envelope[$0] >= envelope[$0 + 1] }.map { Double($0) * hertz }
    }
}
