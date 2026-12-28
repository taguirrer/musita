import Foundation

/// How a dictation is written: the style it is offered in, and whether vowels the user drew
/// out are written as they sounded.
public struct Writing: Codable, Equatable, Sendable {
    public var style: Style
    public var drawnOut: Bool

    public init(style: Style = .asIs, drawnOut: Bool = false) {
        self.style = style
        self.drawnOut = drawnOut
    }
}

/// How dictations are written in one app, when it isn't as everywhere else: casual in
/// WhatsApp, semi-formal in Outlook.
public struct AppRule: Codable, Identifiable, Equatable, Sendable {
    /// The app's bundle identifier.
    public let id: String
    /// Its name when it was added, to show if the app is gone.
    public var name: String
    public var writing: Writing

    public init(id: String, name: String, writing: Writing) {
        self.id = id
        self.name = name
        self.writing = writing
    }
}

/// The user's rules, kept as text in the app's preferences.
public struct AppRules: Equatable, Sendable {
    public private(set) var rules: [AppRule]

    public init(_ rules: [AppRule] = []) { self.rules = rules }

    /// A rule this version can't read (a style from a later one) is left out, not the rest.
    public init(json: String) {
        struct Lenient: Decodable {
            let rule: AppRule?
            init(from decoder: Decoder) throws { rule = try? AppRule(from: decoder) }
        }
        let read = (try? JSONDecoder().decode([Lenient].self, from: Data(json.utf8))) ?? []
        self.init(read.compactMap(\.rule))
    }

    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(rules)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    /// How to write in the app with this bundle identifier; `otherwise` when it has no rule.
    public func writing(in app: String?, otherwise: Writing) -> Writing {
        rules.first { $0.id == app }?.writing ?? otherwise
    }

    /// Adds a rule, or replaces the one the app has.
    public mutating func set(_ rule: AppRule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.append(rule) }
    }

    public mutating func remove(_ id: String) { rules.removeAll { $0.id == id } }
}
