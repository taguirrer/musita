import DictationCore
import Foundation

/// Keeps the app up to date. One that was downloaded gets the versions published, through
/// `ReleaseUpdater`. One built here follows the newest commit of the branch picked in Settings
/// (`origin/main` unless another is chosen), built from the git checkout it was built from (recorded in Info.plist by
/// scripts/build-app.sh). On launch and every few hours it fetches; when the branch has moved it
/// fast-forwards the checkout (or, when the checkout is detached, as a worktree often is, moves
/// it to the branch), runs scripts/build-app.sh in the background, and once no dictation is
/// under way installs the build, which closes this app and opens the new one. A checkout on
/// another branch, with uncommitted changes or with commits of its own is left alone. If the
/// build fails, this app keeps running and says so.
final class Updater: ObservableObject {
    enum Phase: Equatable { case idle, checking, building, waiting, installing }

    /// How the last look ended.
    enum Outcome: Equatable {
        case upToDate
        case refused(UpdatePolicy.Refusal)
        case checkFailed
        case buildFailed
    }

    @Published private(set) var phase = Phase.idle {
        didSet { if phase != oldValue { onPhase() } }
    }
    /// The phase changed: for the menu bar icon, which isn't SwiftUI.
    var onPhase: () -> Void = {}
    /// The app is about to close to install: the last moment to note how it was left.
    var onInstalling: () -> Void = {}
    @Published private(set) var outcome: Outcome?
    /// The branches of origin, as of the last fetch, to pick the one to follow.
    @Published private(set) var branches: [String] = []

    /// The checkout this app was built from; nil for a build that didn't record one.
    static let checkout: URL? = (Bundle.main.object(forInfoDictionaryKey: "MusitaSourceCheckout") as? String)
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
    /// The commit this app was built from.
    static let commit: String? = Bundle.main.object(forInfoDictionaryKey: "MusitaSourceCommit") as? String
    /// Whether this is a beta (docs/beta.md): it follows the list of betas, not the releases'.
    static let isBeta = Bundle.main.object(forInfoDictionaryKey: "MusitaBeta") as? Bool == true
    /// The version of an app that was downloaded; of one built here, its commit, short, as
    /// `git log --oneline` shows it.
    static var version: String {
        if checkout == nil, commit != nil, let released = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            return isBeta ? released + " beta" : released
        }
        return commit.map { String($0.prefix(7)) } ?? "dev"
    }
    /// What tells one version from another: the build number of a downloaded app, or the commit.
    private static let build = ReleaseUpdater.isAvailable ? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String : commit
    /// Whether this app can be updated at all.
    static let isAvailable = checkout != nil || ReleaseUpdater.isAvailable
    /// What git and the build script print, rewritten on each update.
    static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Musita-update.log")

    private let controller: DictationController
    private let queue = DispatchQueue(label: "musita.update", qos: .utility)
    private var timer: Timer?
    private lazy var releases = ReleaseUpdater { [weak self] in self?.handle($0) }

    init(controller: DictationController) {
        self.controller = controller
    }

    func start() {
        sayIfUpdated()
        if ReleaseUpdater.isAvailable { return releases.start(automatic: Settings.autoUpdate) }
        guard let checkout = Self.checkout else {
            Log.write("update: this build doesn't record its source checkout; not updating")
            return
        }
        // What the last fetch left, so the picker has the branches before the first check.
        queue.async {
            let found = Self.listBranches(checkout)
            DispatchQueue.main.async { self.branches = found }
        }
        // Let the engine load first: the fetch and build are in no hurry.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.checkIfEnabled(onLaunch: true) }
        // Short ticks so a Mac that slept through the interval looks soon after it wakes.
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.checkIfEnabled(onLaunch: false)
        }
    }

    /// Puts the updater in `phase` without doing anything, for `Snapshot`.
    func pretend(_ phase: Phase) { self.phase = phase }

    /// The "check for updates now" button: also tries again a commit that failed to build.
    func checkNow() {
        ReleaseUpdater.isAvailable ? releases.checkNow() : check(manual: true)
    }

    /// The switch in Settings was flipped. Building here looks at it before each check.
    func autoUpdateChanged() {
        if ReleaseUpdater.isAvailable { releases.setAutomatic(Settings.autoUpdate) }
    }

    /// A branch was picked in Settings: look at it right away. If a look or build is under way,
    /// the next check follows the new branch.
    func branchChanged() {
        outcome = nil
        check(manual: true)
    }

    /// A new version is on its way: being built, or ready to install.
    var isUpdating: Bool { phase == .building || phase == .waiting || phase == .installing }

    /// What the menu bar panel says while a new version is on its way; nil otherwise.
    var notice: String? {
        switch phase {
        case .building: return tr("Preparando una versión nueva…", "Preparing a new version…")
        case .waiting: return tr("Versión nueva lista · se instala al dejar de dictar y corregir", "New version ready · installs once you stop dictating and editing")
        case .installing: return tr("Actualizando: Musita se cierra y vuelve en unos segundos", "Updating: Musita closes and comes back in a few seconds")
        case .idle, .checking: return nil
        }
    }

    /// What the updater is doing or last found, for Settings.
    var line: String {
        switch phase {
        case .checking: return tr("Buscando cambios en \(Settings.updateBranch)…", "Looking for changes on \(Settings.updateBranch)…")
        case .building: return tr("Compilando la versión nueva…", "Building the new version…")
        case .waiting: return tr("Lista; se instala al dejar de dictar y corregir", "Ready; installs once you stop dictating and editing")
        case .installing: return tr("Instalando…", "Installing…")
        case .idle: break
        }
        if ReleaseUpdater.isAvailable {
            switch outcome {
            case .upToDate: return tr("Al día", "Up to date")
            case .checkFailed: return tr("No se pudo buscar; mira el registro", "Couldn't look for updates; see the log")
            case .buildFailed: return tr("No se pudo instalar la versión nueva; sigue esta", "Couldn't install the new version; keeping this one")
            default: return tr("Se descargan solas y se instalan cuando no dictas", "They download by themselves and install when you aren't dictating")
            }
        }
        switch outcome {
        case nil: return tr("Compila lo nuevo de \(Settings.updateBranch) cada pocas horas", "Builds what's new on \(Settings.updateBranch) every few hours")
        case .upToDate: return tr("Al día con \(Settings.updateBranch)", "Up to date with \(Settings.updateBranch)")
        case let .refused(why): return why.message
        case .checkFailed: return tr("No se pudo consultar GitHub; mira el registro", "Couldn't reach GitHub; see the log")
        case .buildFailed: return tr("La versión nueva no compiló; sigue esta", "The new version didn't build; keeping this one")
        }
    }

    // MARK: Downloaded versions

    private func handle(_ event: ReleaseUpdater.Event) {
        switch event {
        case let .ready(build, version, install):
            Log.write("update: \(version) (\(build)) is downloaded")
            phase = .waiting
            Settings.installingUpdate = build  // here, as it is also installed if the app quits
            whenQuiet { [weak self] in
                guard let self else { return }
                self.phase = .installing
                Log.write("update: installing \(version)")
                self.onInstalling()
                self.controller.sayUpdating()
                install()
            }
        case .upToDate:
            Log.write("update: up to date at \(Self.version)")
            outcome = .upToDate
        case let .checkFailed(error):
            Log.write("update: couldn't look for a new version: \(error.localizedDescription)")
            outcome = .checkFailed
        case let .installFailed(error):
            Log.write("update: couldn't install the new version: \(error.localizedDescription)")
            Settings.installingUpdate = nil
            Settings.reopenAfterUpdate = nil
            phase = .idle
            outcome = .buildFailed
            controller.notify(tr("No se pudo actualizar Musita; sigue esta versión", "Couldn't update Musita; keeping this version"))
        }
    }

    // MARK: Checking

    private func checkIfEnabled(onLaunch: Bool) {
        guard Settings.autoUpdate else { return }
        guard onLaunch || UpdatePolicy.isDue(lastCheck: Settings.lastUpdateCheck, now: Date()) else { return }
        check(manual: false)
    }

    private func check(manual: Bool) {
        guard phase == .idle, let checkout = Self.checkout else { return }
        phase = .checking
        Settings.lastUpdateCheck = Date()
        let branch = Settings.updateBranch
        queue.async {
            let result = Result { try Self.inspect(checkout, following: branch) }
            let found = Self.listBranches(checkout)
            DispatchQueue.main.async {
                self.branches = found
                self.decide(result, branch: branch, in: checkout, manual: manual)
            }
        }
    }

    private func decide(_ result: Result<UpdatePolicy.Checkout, Error>, branch: String, in checkout: URL, manual: Bool) {
        let state: UpdatePolicy.Checkout
        switch result {
        case let .success(found):
            state = found
        case let .failure(error):
            Log.write("update: couldn't check \(checkout.path): \(error.localizedDescription)")
            phase = .idle
            outcome = .checkFailed
            return
        }
        let decision = UpdatePolicy.decide(state, branch: branch, running: Self.commit, failed: Settings.failedUpdate, manual: manual)
        switch decision {
        case .upToDate:
            Log.write("update: up to date at \(state.head.prefix(7))")
            phase = .idle
            outcome = .upToDate
        case let .refuse(why):
            Log.write("update: not updating \(checkout.path): \(why)")
            phase = .idle
            outcome = .refused(why)
        case let .update(commit, pull):
            Log.write("update: building \(commit.prefix(7)) of \(branch)" + (pull ? " from \(state.head.prefix(7))" : ""))
            build(commit, pull: pull ? (state.isDetached ? .jump : .fastForward) : nil, in: checkout)
        }
    }

    /// Fetches every branch of origin and reads where the checkout stands against `branch`.
    /// Runs on `queue`.
    private static func inspect(_ checkout: URL, following branch: String) throws -> UpdatePolicy.Checkout {
        try git(["fetch", "--quiet", "--prune", "origin"], in: checkout, timeout: 120)
        let ref = "refs/remotes/origin/\(branch)"
        let state = UpdatePolicy.Checkout(
            branch: try git(["rev-parse", "--abbrev-ref", "HEAD"], in: checkout),
            hasLocalChanges: UpdatePolicy.hasLocalChanges(porcelain: try git(["status", "--porcelain"], in: checkout)),
            head: try git(["rev-parse", "HEAD"], in: checkout),
            remote: nil, remoteContainsHead: false,
            headIsOnABranch: !(try git(["for-each-ref", "--count=1", "--contains", "HEAD", "--format=%(refname)",
                                        "refs/heads", "refs/remotes"], in: checkout)).isEmpty)
        let found = try run("/usr/bin/git", ["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"], in: checkout)
        guard found.status == 0 else { return state }
        let ancestor = try run("/usr/bin/git", ["merge-base", "--is-ancestor", "HEAD", ref], in: checkout)
        guard ancestor.status == 0 || ancestor.status == 1 else { throw Failure(command: "git merge-base", output: ancestor.output) }
        var known = state
        known.remote = found.output.trimmingCharacters(in: .whitespacesAndNewlines)
        known.remoteContainsHead = ancestor.status == 0
        return known
    }

    /// The branches origin had at the last fetch; empty if git can't say. Runs on `queue`.
    private static func listBranches(_ checkout: URL) -> [String] {
        let refs = (try? git(["for-each-ref", "--format=%(refname)", "refs/remotes/origin"], in: checkout)) ?? ""
        return UpdatePolicy.branches(refs: refs)
    }

    // MARK: Building and installing

    /// How the checkout gets to the new commit.
    private enum Move {
        /// `git merge --ff-only`, on the followed branch.
        case fastForward
        /// `git checkout --detach`, for a detached checkout: no local branch is made or moved,
        /// so a branch checked out in another worktree is no obstacle.
        case jump
    }

    private func build(_ commit: String, pull: Move?, in checkout: URL) {
        phase = .building
        queue.async {
            let log = Self.openLog()
            log?.write(Data("\(Date().formatted(.iso8601)) updating \(checkout.path) to \(commit)\n".utf8))
            do {
                switch pull {
                case .fastForward?: try Self.git(["merge", "--ff-only", "--quiet", commit], in: checkout)
                case .jump?: try Self.git(["checkout", "--quiet", "--detach", commit], in: checkout)
                case nil: break
                }
                // Building takes minutes, and the app is still the one in use meanwhile.
                let result = try Self.run("/bin/bash", ["scripts/build-app.sh"], in: checkout, log: log, timeout: 3600)
                guard result.status == 0 else { throw Failure(command: "scripts/build-app.sh", output: "exit \(result.status)") }
                DispatchQueue.main.async { self.built(commit, in: checkout) }
            } catch {
                log?.write(Data("\(error.localizedDescription)\n".utf8))
                DispatchQueue.main.async { self.failed(commit, error) }
            }
            try? log?.close()
        }
    }

    private func failed(_ commit: String, _ error: Error) {
        Log.write("update: \(commit.prefix(7)) failed: \(error.localizedDescription) (see \(Self.logURL.path))")
        Settings.failedUpdate = commit
        phase = .idle
        outcome = .buildFailed
        controller.notify(tr("No se pudo actualizar Musita; sigue esta versión", "Couldn't update Musita; keeping this version"))
    }

    private func built(_ commit: String, in checkout: URL) {
        Settings.failedUpdate = nil
        phase = .waiting
        whenQuiet { [weak self] in self?.install(commit, from: checkout) }
    }

    /// Installing closes the app, so it waits for a moment without dictation.
    private func whenQuiet(_ install: @escaping () -> Void) {
        guard UpdatePolicy.canInstall(busy: controller.isBusy || controller.training.isRunning, editing: controller.isWatchingEdits,
                                      lastDictation: controller.lastDictation, now: Date()) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.whenQuiet(install) }
            return
        }
        install()
    }

    private func install(_ commit: String, from checkout: URL) {
        phase = .installing
        Log.write("update: installing \(commit.prefix(7))")
        Settings.installingUpdate = commit
        onInstalling()
        controller.sayUpdating()
        // The script closes this app and opens the new one, so it isn't waited for; it only
        // reports back if it fails before that.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["scripts/build-app.sh", "--install-only"]
        process.currentDirectoryURL = checkout
        process.environment = Self.environment
        process.standardInput = FileHandle.nullDevice
        let log = Self.openLog()
        process.standardOutput = log
        process.standardError = log
        process.terminationHandler = { [weak self] process in
            try? log?.close()
            guard process.terminationStatus != 0 else { return }
            DispatchQueue.main.async {
                Settings.installingUpdate = nil
                Settings.reopenAfterUpdate = nil
                self?.failed(commit, Failure(command: "scripts/build-app.sh --install-only", output: "exit \(process.terminationStatus)"))
            }
        }
        do {
            try process.run()
        } catch {
            Settings.installingUpdate = nil
            Settings.reopenAfterUpdate = nil
            failed(commit, error)
        }
    }

    /// After an update the new app says it is new, once.
    private func sayIfUpdated() {
        guard let installing = Settings.installingUpdate else { return }
        Settings.installingUpdate = nil
        guard installing == Self.build else { return }
        Log.write("update: now running \(Self.version)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.controller.notify(tr("Musita actualizado a \(Self.version)", "Musita updated to \(Self.version)"))
        }
    }

    // MARK: Running commands

    struct Failure: LocalizedError {
        let command: String
        let output: String
        var errorDescription: String? { "\(command): \(output.trimmingCharacters(in: .whitespacesAndNewlines))" }
    }

    /// Apps opened from Finder get a bare PATH; the build needs Homebrew's.
    private static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["GIT_TERMINAL_PROMPT"] = "0"  // fail rather than wait for a password
        return environment
    }

    private static func openLog() -> FileHandle? {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        return try? FileHandle(forWritingTo: logURL)
    }

    /// Runs git and returns what it printed, trimmed; throws if it fails.
    @discardableResult
    private static func git(_ arguments: [String], in directory: URL, timeout: TimeInterval = 60) throws -> String {
        let result = try run("/usr/bin/git", arguments, in: directory, timeout: timeout)
        guard result.status == 0 else { throw Failure(command: "git \(arguments.first ?? "")", output: result.output) }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs a command to the end, or until `timeout`. Its output goes to `log` if given, else
    /// to a file it is read back from (a pipe could be held open by a child, like ssh).
    private static func run(_ tool: String, _ arguments: [String], in directory: URL, log: FileHandle? = nil,
                            timeout: TimeInterval = 60) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let capture = FileManager.default.temporaryDirectory.appendingPathComponent("musita-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: capture) }
        let output: FileHandle
        if let log {
            output = log
        } else {
            FileManager.default.createFile(atPath: capture.path, contents: nil)
            output = try FileHandle(forWritingTo: capture)
        }
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        process.waitUntilExit()
        deadline.cancel()
        if log == nil { try? output.close() }
        let text = log == nil ? (try? String(contentsOf: capture, encoding: .utf8)) ?? "" : ""
        return (process.terminationStatus, text)
    }
}
