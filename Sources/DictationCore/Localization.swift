import Foundation

/// The language the app speaks in: the one chosen in Settings or, until then, the Mac's.
public enum UILanguage: String, CaseIterable {
    case es, en

    /// The defaults key the Settings window writes.
    public static let key = "uiLanguage"

    public static var current: UILanguage {
        UILanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? system
    }

    /// The one for this Mac.
    public static let system = suited(to: Locale.preferredLanguages)

    /// Spanish for whoever has Spanish, or another of Spain's languages, before English.
    static func suited(to languages: [String]) -> UILanguage {
        for language in languages {
            switch Locale.Language(identifier: language).languageCode?.identifier {
            case "es", "ca", "gl", "eu": return .es
            case "en": return .en
            default: continue
            }
        }
        return .en
    }
}

/// The text in the language chosen for the app: Spanish first, English second, both written
/// out where they are used so each reads as a sentence and not as a key.
public func tr(_ spanish: String, _ english: String) -> String {
    UILanguage.current == .en ? english : spanish
}
