import Foundation

/// The decisions behind updating the app from the git checkout it was built from: when to
/// look, whether the checkout may be touched, and whether there is something to build. The
/// app runs git and the build script; everything it decides with their output is here.
public enum UpdatePolicy {
    /// The branch the app follows unless the user picks another.
    public static let defaultBranch = "main"
    /// How often to look for new commits while the app is running.
    public static let interval: TimeInterval = 4 * 3600

    /// True when the last look was long enough ago (or never happened, or the clock went back).
    public static func isDue(lastCheck: Date?, now: Date, interval: TimeInterval = interval) -> Bool {
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed >= interval || elapsed < 0
    }

    /// Whether `git status --porcelain` lists changes to tracked files. Untracked files don't
    /// count: a fast-forward refuses by itself to overwrite one.
    public static func hasLocalChanges(porcelain: String) -> Bool {
        porcelain.split(whereSeparator: \.isNewline).contains { !$0.hasPrefix("??") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Remote branches as `git for-each-ref --format=%(refname) refs/remotes/origin` lists them,
    /// shortened and sorted, the default branch first. `origin/HEAD` is an alias, not a branch.
    public static func branches(refs: String, defaultBranch: String = defaultBranch) -> [String] {
        let prefix = "refs/remotes/origin/"
        let names = Set(refs.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let ref = line.trimmingCharacters(in: .whitespaces)
            guard ref.hasPrefix(prefix) else { return nil }
            let name = String(ref.dropFirst(prefix.count))
            return name.isEmpty || name == "HEAD" ? nil : name
        })
        return names.sorted { a, b in
            if (a == defaultBranch) != (b == defaultBranch) { return a == defaultBranch }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    /// What git says about the checkout, after fetching.
    public struct Checkout: Equatable, Sendable {
        /// `git rev-parse --abbrev-ref HEAD`: a branch name, or "HEAD" when detached.
        public var branch: String
        public var hasLocalChanges: Bool
        /// The checkout's commit.
        public var head: String
        /// The followed branch's commit on origin; nil when origin has no such branch.
        public var remote: String?
        /// `git merge-base --is-ancestor HEAD origin/<branch>`: true when the remote branch is
        /// HEAD or ahead of it, so it can be fast-forwarded.
        public var remoteContainsHead: Bool
        /// Some branch, local or remote, has HEAD's commit, so moving a detached HEAD elsewhere
        /// loses nothing.
        public var headIsOnABranch: Bool

        public init(branch: String, hasLocalChanges: Bool, head: String, remote: String?, remoteContainsHead: Bool,
                    headIsOnABranch: Bool = true) {
            self.branch = branch
            self.hasLocalChanges = hasLocalChanges
            self.head = head
            self.remote = remote
            self.remoteContainsHead = remoteContainsHead
            self.headIsOnABranch = headIsOnABranch
        }

        public var isDetached: Bool { branch == "HEAD" }
    }

    /// Why the checkout is left alone.
    public enum Refusal: Equatable, Sendable {
        /// The checkout is on a branch of its own, not the one followed.
        case otherBranch(branch: String, wanted: String)
        /// Origin has no branch by that name (deleted, or renamed).
        case noSuchBranch(String)
        case localChanges
        /// It has commits the followed branch doesn't: a fast-forward is impossible.
        case diverged(branch: String)
        /// A detached checkout whose commit no branch has: moving it would lose that commit.
        case commitsOffBranch
        /// Building this commit failed before; an automatic check doesn't try it again.
        case failedBefore(commit: String)
    }

    public enum Decision: Equatable, Sendable {
        /// The app runs the newest commit.
        case upToDate
        /// Move the checkout to `commit` if `pull` (a fast-forward on the branch, or a jump
        /// when detached), then build it and install it.
        case update(commit: String, pull: Bool)
        case refuse(Refusal)
    }

    /// - Parameters:
    ///   - branch: the branch to follow, on origin.
    ///   - running: the commit the running app was built from; nil when unknown.
    ///   - failed: the last commit whose build failed.
    ///   - manual: asked for by the user, who gets a failed commit tried again.
    public static func decide(_ checkout: Checkout, branch: String = defaultBranch, running: String?, failed: String?,
                              manual: Bool) -> Decision {
        guard checkout.hasLocalChanges == false else { return .refuse(.localChanges) }
        guard let remote = checkout.remote else { return .refuse(.noSuchBranch(branch)) }
        if checkout.isDetached {
            // A detached checkout, as a worktree often is, follows the branch by jumping to it;
            // only a commit no branch has would be lost.
            guard checkout.remoteContainsHead || checkout.headIsOnABranch else { return .refuse(.commitsOffBranch) }
        } else {
            // A checkout on a branch of its own is someone's work: it is never switched.
            guard checkout.branch == branch else { return .refuse(.otherBranch(branch: checkout.branch, wanted: branch)) }
            guard checkout.remoteContainsHead else { return .refuse(.diverged(branch: branch)) }
        }
        let pull = remote != checkout.head
        // Pulled but never built (a build that failed, or a pull by hand) counts too.
        let stale = running.map { $0 != checkout.head } ?? false
        guard pull || stale else { return .upToDate }
        let target = remote
        if !manual, target == failed { return .refuse(.failedBefore(commit: target)) }
        return .update(commit: target, pull: pull)
    }

    /// Whether the app may close for the install: no dictation under way, none just finished
    /// (whose field it may still be watching to learn from), and not in the middle of a burst.
    public static func canInstall(busy: Bool, editing: Bool = false, lastDictation: Date?, now: Date,
                                  quiet: TimeInterval = 90) -> Bool {
        // Mid-message, closing the app would lose what the user is fixing by hand.
        guard !busy, !editing else { return false }
        guard let lastDictation else { return true }
        return now.timeIntervalSince(lastDictation) >= quiet
    }
}

extension UpdatePolicy.Refusal {
    /// What the user reads in Settings.
    public var message: String {
        switch self {
        case let .otherBranch(branch, wanted):
            return tr("El código está en la rama «\(branch)», no en «\(wanted)»", "The source is on “\(branch)”, not “\(wanted)”")
        case let .noSuchBranch(branch):
            return tr("origin no tiene la rama «\(branch)»", "origin has no branch “\(branch)”")
        case .localChanges:
            return tr("El código tiene cambios sin guardar en git", "The source has uncommitted changes")
        case let .diverged(branch):
            return tr("El código tiene commits que origin/\(branch) no tiene", "The source has commits origin/\(branch) doesn't")
        case .commitsOffBranch:
            return tr("El código está en un commit que ninguna rama tiene", "The source is on a commit no branch has")
        case let .failedBefore(commit):
            return tr("La versión \(commit.prefix(7)) no compiló; pulsa «Buscar actualizaciones ahora»", "Version \(commit.prefix(7)) didn't build; click “Check for updates now”")
        }
    }
}
