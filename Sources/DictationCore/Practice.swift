import Foundation

/// Reading a noted word aloud in a few sentences, which teaches it far better than waiting for it
/// to come up (training/spike): the text is known, and so is that the word was said.
public enum Practice {
    /// How many sentences are read at a time.
    public static let count = 5

    /// They have to do for a person, a place, a company or a piece of jargon: nobody is asked
    /// which it is.
    static let sentences = [
        "es": ["Ayer estuvimos hablando de {x} un buen rato.", "Mañana te cuento lo de {x}.",
               "¿Qué pasó al final con {x}?", "Me han vuelto a preguntar por {x}.",
               "Lo primero es {x}, lo demás puede esperar.", "Esto no tiene nada que ver con {x}.",
               "Búscame lo que tengamos sobre {x}, por favor.", "En el correo pone {x}, tal como suena.",
               "Apunta {x} en la lista de esta semana.", "Todavía no sabemos nada de {x}.",
               "Si te preguntan por {x}, me avisas.", "Hay que revisar lo de {x} antes del viernes.",
               "La primera vez que oí hablar de {x} fue en verano.", "Creo que {x} sale en la segunda página.",
               "¿Has visto lo que dicen de {x}?"],
        "en": ["We talked about {x} for a while yesterday.", "I'll tell you about {x} tomorrow.",
               "What happened with {x} in the end?", "They asked me about {x} again.",
               "First comes {x}, the rest can wait.", "This has nothing to do with {x}.",
               "Please find me what we have on {x}.", "The email says {x}, just as it sounds.",
               "Put {x} on this week's list.", "We still haven't heard about {x}.",
               "If anyone asks about {x}, let me know.", "We need to go over {x} before Friday.",
               "I first heard of {x} last summer.", "I think {x} is on the second page.",
               "Have you seen what they say about {x}?"],
        // None with "de", which would be "d'" before some names.
        "ca": ["Ahir vam estar parlant una bona estona sobre {x}.", "Demà t'explico això que va passar amb {x}.",
               "Què va passar al final amb {x}?", "M'han tornat a preguntar per {x}.",
               "El primer és {x}, la resta pot esperar.", "Això no té res a veure amb {x}.",
               "Busca'm el que tinguem sobre {x}, si us plau.", "Al correu hi posa {x}, tal com sona.",
               "Apunta {x} a la llista d'aquesta setmana.", "Encara no sabem res sobre {x}.",
               "Si et pregunten per {x}, m'avises.", "Hem de revisar el tema amb {x} abans de divendres.",
               "La primera vegada que vaig sentir {x} va ser a l'estiu.", "Crec que {x} surt a la segona pàgina.",
               "Has vist el que diuen sobre {x}?"],
    ]

    /// The next sentences to read for a word. None comes back until all have been read: one the
    /// model was trained on would tell nothing in the exam.
    public static func lines(for pair: LearnedPair, language: String) -> [String] {
        guard let all = sentences[language] else { return [] }
        // Each word starts at another one.
        let start = Int(pair.id.uuid.0) + pair.practiced
        return (0..<count).map { all[(start + $0) % all.count].replacingOccurrences(of: "{x}", with: pair.meant) }
    }

    /// An id for the recording of the `number`th sentence kept, from 0: the second of each five is
    /// for the exam, so there is always one to tell whether the word was learned.
    public static func id(_ number: Int) -> UUID {
        while true {
            let id = UUID()
            if TrainingSet.isForExam(id) == (number % count == 1) { return id }
        }
    }

    public enum Problem: Equatable { case silent, short, long, different }

    /// What is wrong with a recording before it is listened to.
    public static func problem(_ samples: [Float], silenceLevel: Float) -> Problem? {
        let seconds = Audio.seconds(samples)
        if seconds > TrainingSet.longest { return .long }
        if !Audio.mayHoldSpeech(samples, silenceLevel: silenceLevel) { return .silent }
        return seconds < 0.8 ? .short : nil
    }

    /// Whether what the engine heard is the sentence, whatever it made of the word itself.
    public static func matches(_ line: String, word: String, heard: String) -> Bool {
        var around = Exam.words(line)
        let name = Exam.words(word)
        if !name.isEmpty, let at = around.indices.first(where: { around[$0...].starts(with: name) }) {
            around.removeSubrange(at..<at + name.count)
        }
        let written = Exam.words(heard)
        guard !around.isEmpty else { return !written.isEmpty }
        // Extra words are what the name came out as; many more, and something else was said too.
        let kept = around.count + written.count - Exam.insertionsAndDeletions(around, written)
        return Double(kept / 2) >= 0.6 * Double(around.count) && written.count <= around.count + max(4, name.count * 3)
    }
}
