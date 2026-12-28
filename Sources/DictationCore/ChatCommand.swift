import Foundation

/// What the user can order in chat mode. By fixed words, never by a model: a phrase is an order
/// only when it is nothing else, so "tengo que enviar el informe" is written like any other.
public enum ChatCommand: Equatable, Sendable, CaseIterable {
    case send
    /// Takes back the last phrase.
    case erase
    case pause
    /// Goes back to writing down what is said.
    case resume
    /// The summary again.
    case again
    /// The whole answer, not its summary.
    case whole
    /// Takes back an order to send.
    case cancel
    case end

    private var phrases: [String] {
        switch self {
        case .send: return ["enviar", "envía", "envíalo", "enviar mensaje", "envía el mensaje", "mándalo", "enter", "intro", "send", "send it", "send message"]
        case .erase: return ["borra eso", "borrar eso", "borra lo último", "bórralo", "delete that", "scratch that", "erase that"]
        case .pause: return ["pausa", "pausa la charla", "pause", "pause chat"]
        case .resume: return ["sigue", "seguimos", "escribe", "escucha", "continúa", "resume", "keep going", "start writing"]
        case .again: return ["repite", "repítelo", "repítemelo", "repeat", "repeat that", "say that again"]
        case .whole: return ["léemela entera", "léela entera", "léemelo entero", "léelo entero", "léemelo todo", "lee la respuesta entera", "read it all", "read the whole thing"]
        case .cancel: return ["cancela", "cancelar", "no envíes", "no lo envíes", "espera", "cancel", "don't send", "wait"]
        case .end: return ["termina la charla", "terminar la charla", "fin de la charla", "cierra la charla", "end chat", "end the chat", "stop chat"]
        }
    }

    private static let table: [String: ChatCommand] = {
        var table: [String: ChatCommand] = [:]
        for command in allCases { for phrase in command.phrases { table[plain(phrase)] = command } }
        return table
    }()

    /// What a phrase, heard between two pauses, is.
    /// - Returns: the words to write, if any, and the order, if any. Both only when the phrase ends
    ///   in "Enviar" as a sentence of its own: the user didn't pause long enough before it.
    public static func parse(_ heard: String) -> (text: String?, command: ChatCommand?) {
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty else { return (nil, nil) }
        if let command = table[plain(heard)] { return (nil, command) }
        let body = heard[...(heard.lastIndex { $0.isLetter || $0.isNumber } ?? heard.startIndex)]
        if let stop = body.lastIndex(where: { ".!?…\n".contains($0) }), table[plain(String(body[body.index(after: stop)...]))] == .send {
            return (String(body[...stop]).trimmingCharacters(in: .whitespacesAndNewlines), .send)
        }
        return (heard, nil)
    }

    /// Without marks, accents or capitals, so it doesn't matter how the engine wrote it.
    private static func plain(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")
    }
}
