import Foundation

/// What a version brings: one line per feature, each with a symbol and, where it helps, a
/// button that opens the thing so the user can try it there and then.
public struct NewsRelease: Equatable, Sendable {
    /// Never changes once shipped: it is what marks the release as seen.
    public let id: String
    public let title: String
    public let steps: [NewsStep]

    public init(id: String, title: String, steps: [NewsStep]) {
        self.id = id
        self.title = title
        self.steps = steps
    }
}

public struct NewsStep: Equatable, Sendable {
    /// An SF Symbol.
    public let symbol: String
    public let title: String
    public let body: String
    /// What "Try it" does; nil, no button.
    public let action: NewsAction?

    public init(symbol: String, title: String, body: String, action: NewsAction? = nil) {
        self.symbol = symbol
        self.title = title
        self.body = body
        self.action = action
    }
}

/// What a feature's "Try it" button opens.
public enum NewsAction: String, Sendable {
    case openPanel, openHistory, openVoiceSettings, openStyleSettings, openLearningSettings, openPrivacySettings
}

/// One feature, with the release it belongs to.
public struct NewsPage: Equatable, Sendable {
    public let release: NewsRelease
    public let step: NewsStep
}

public enum News {
    /// What to tell at launch: the releases not seen yet, oldest first, so the list goes in
    /// the order things arrived. Someone opening Musita for the first time gets none: what is
    /// new to them is all of it, and the setup already shows the way.
    /// - Parameters:
    ///   - releases: every release, newest first, as the catalogue lists them.
    ///   - seen: the ids already shown.
    ///   - newUser: nothing dictated yet and the permissions not granted.
    public static func unseen(_ releases: [NewsRelease], seen: Set<String>, newUser: Bool) -> [NewsRelease] {
        guard !newUser else { return [] }
        return releases.filter { !seen.contains($0.id) }.reversed()
    }

    /// Every feature to tell, release after release.
    public static func pages(_ releases: [NewsRelease]) -> [NewsPage] {
        releases.flatMap { release in release.steps.map { NewsPage(release: release, step: $0) } }
    }
}
