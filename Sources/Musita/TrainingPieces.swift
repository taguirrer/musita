import DictationCore
import Foundation

/// What learning the user's voice needs and the app doesn't carry, about 1 GB fetched when the user
/// turns it on: Python with the packages that train, the models' descriptions and sentences
/// read by strangers (`training/night/prepare.py`). It lives in a folder of its own that nothing
/// else on the Mac uses, and goes when they turn it off.
///
/// Everything has a fixed version and is checked against a checksum written down in the app: uv,
/// which fetches the rest, here; Python's, inside uv; the packages', in requirements.txt; the
/// model's and the sentences', in prepare.py.
final class TrainingPieces {
    private static let uv = (url: URL(string: "https://github.com/astral-sh/uv/releases/download/0.11.19/uv-aarch64-apple-darwin.tar.gz")!,
                             bytes: Int64(20_810_636), sha256: "d8f59c38e8c4168ee468d423cd63184be12fa6995a4283d41ee1a14d003c9453")
    private static let pythonVersion = "3.12.13"
    /// What there has to be free to start: the pieces while they are unpacked, and room for a new
    /// model next to the one in use.
    static let room: Int64 = 7_000_000_000

    /// The programs that train, from `training/night`: inside the app or, when it is run without
    /// being packaged, where `MUSITA_TRAINING` says.
    static let scripts: URL? = {
        let folder = ProcessInfo.processInfo.environment["MUSITA_TRAINING"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.resourceURL?.appendingPathComponent("Training")
        return folder.flatMap { FileManager.default.fileExists(atPath: $0.appendingPathComponent("train.py").path) ? $0 : nil }
    }()

    let folder: URL
    private let lock = NSLock()
    private var cancelled = false
    private var helper: Helper?
    private var download: FileDownload?

    init(folder: URL) { self.folder = folder }

    var python: URL { folder.appendingPathComponent("env/bin/python") }
    /// How an engine's model is put together.
    func model(of engine: TeachableEngine) -> URL { folder.appendingPathComponent(engine.rawValue) }
    var speech: URL { folder.appendingPathComponent("speech") }
    private var ready: URL { folder.appendingPathComponent("ready") }

    /// Says which pieces these are: another version of the app may need others.
    private static let version: String = {
        let files = ["requirements.txt", "prepare.py"].compactMap { name in
            scripts.flatMap { try? Data(contentsOf: $0.appendingPathComponent(name)) }
        }
        return SampleBlocks.digest([Data(pythonVersion.utf8)] + files)
    }()

    var isReady: Bool { Self.scripts != nil && (try? String(contentsOf: ready, encoding: .utf8)) == Self.version }

    /// Fetches them all, blocking this thread, not the main one. What was half done before is
    /// started over.
    /// - Parameter onProgress: how far it has got, from 0 to 1, on any thread.
    func fetch(onProgress: @escaping (Double) -> Void) throws {
        guard let scripts = Self.scripts else { throw Helper.Failure(what: "no training programs") }
        let fm = FileManager.default
        delete()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free > Self.room else {
            throw EngineError(tr("No hay espacio en el disco: hacen falta \(Self.room / 1_000_000_000) GB libres",
                                          "Not enough disk space: it takes \(Self.room / 1_000_000_000) GB free"))
        }
        let archive = folder.appendingPathComponent("uv.tar.gz"), uv = folder.appendingPathComponent("uv")
        try fetchUV(to: archive)
        onProgress(0.03)
        try run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", archive.path, "-C", folder.path, "--strip-components", "1"])
        let environment = Helper.environment([
            "UV_NO_CONFIG": "1", "UV_CACHE_DIR": folder.appendingPathComponent("cache").path,
            "UV_PYTHON_INSTALL_DIR": folder.appendingPathComponent("python").path, "UV_PYTHON_INSTALL_BIN": "0",
            "UV_PYTHON_PREFERENCE": "only-managed",
        ])
        try run(uv, ["python", "install", Self.pythonVersion], environment)
        try run(uv, ["venv", "--python", Self.pythonVersion, folder.appendingPathComponent("env").path], environment)
        onProgress(0.08)
        try run(uv, ["pip", "install", "--python", python.path, "--require-hashes", "--only-binary", ":all:",
                     "-r", scripts.appendingPathComponent("requirements.txt").path], environment)
        onProgress(0.6)
        try run(python, ["-B", scripts.appendingPathComponent("prepare.py").path, folder.path]) { line in
            guard let part = try? JSONDecoder().decode([String: Double].self, from: Data(line.utf8))["part"] else { return }
            onProgress(0.6 + 0.4 * part)
        }
        for name in ["uv.tar.gz", "uv", "uvx", "cache"] { try? fm.removeItem(at: folder.appendingPathComponent(name)) }
        try Self.version.write(to: ready, atomically: true, encoding: .utf8)
    }

    /// `fetch` throws `CancellationError`. These pieces can't be fetched again with this object.
    func cancel() {
        lock.withLock {
            cancelled = true
            helper?.stop()
            download?.cancel()
        }
    }

    /// From now on they aren't ready, though it takes a moment to delete them.
    func forget() { try? FileManager.default.removeItem(at: ready) }

    func delete() { try? FileManager.default.removeItem(at: folder) }

    private func fetchUV(to archive: URL) throws {
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<Void, FileDownload.Failure> = .failure(.cancelled)
        let task = FileDownload(url: Self.uv.url, to: archive, bytes: Self.uv.bytes, sha256: Self.uv.sha256, onProgress: { _, _ in }) {
            outcome = $0
            done.signal()
        }
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            download = task
        }
        task.start()
        done.wait()
        if case .failure(.cancelled) = outcome { throw CancellationError() }
        try outcome.get()
    }

    private func run(_ program: URL, _ arguments: [String], _ environment: [String: String] = Helper.environment(),
                     onLine: @escaping (String) -> Void = { _ in }) throws {
        let helper = Helper(program, arguments, environment: environment, folder: folder)
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            self.helper = helper
        }
        try helper.run(onLine: onLine)
    }
}
