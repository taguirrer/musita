import DictationCore
import Engines
import Foundation

/// Fetches model files from `ModelCatalog` into the app's Models folder, one `FileDownload` per
/// file, and publishes how far each has got. Besides the panel's voice (`Speaker`) and the
/// updater, this is the only code in Musita that touches the network, and only ever for a model
/// the user asked for.
final class ModelDownloads: ObservableObject {
    struct Job: Equatable {
        let model: DownloadableModel
        var received: Int64 = 0
        var phase = FileDownload.Phase.downloading
        var total: Int64 { model.bytes }

        /// "0 KB", not "Zero KB".
        private static let bytes: ByteCountFormatter = {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            formatter.allowsNonnumericFormatting = false
            return formatter
        }()

        var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }

        /// "312 MB of 1.6 GB · 19 %".
        var line: String {
            if phase == .checking { return tr("Comprobando que ha llegado bien…", "Checking that it arrived intact…") }
            let done = Self.bytes.string(fromByteCount: received)
            let all = Self.bytes.string(fromByteCount: total)
            let percent = Int((fraction * 100).rounded(.down))
            let line = tr("\(done) de \(all) · \(percent) %", "\(done) of \(all) · \(percent)%")
            return phase == .waiting ? tr("Esperando conexión · \(line)", "Waiting for a connection · \(line)") : line
        }
    }

    struct Failure: LocalizedError {
        let message: String
        let cancelled: Bool
        var errorDescription: String? { message }
    }

    /// The downloads under way, by file name.
    @Published private(set) var jobs: [String: Job] = [:]

    private var tasks: [String: FileDownload] = [:]
    private var waiting: [String: [(Failure?) -> Void]] = [:]

    private static func destination(_ model: DownloadableModel) -> URL {
        EngineLocator.modelsFolder.appendingPathComponent(model.file)
    }

    func job(_ model: DownloadableModel) -> Job? { jobs[model.file] }

    /// Shows `model` as coming, `fraction` of the way, without fetching anything: for `Snapshot`.
    func pretend(_ model: DownloadableModel, fraction: Double) {
        jobs[model.file] = Job(model: model, received: Int64(Double(model.bytes) * fraction))
    }

    /// The first of `models` still coming, to show one bar for a group (a model and its VAD).
    func job(any models: [DownloadableModel]) -> Job? {
        models.lazy.compactMap { self.jobs[$0.file] }.max { $0.total < $1.total }
    }

    /// Whether the user already asked for one of `models` and the app closed before it was here.
    func wasInterrupted(_ models: [DownloadableModel]) -> Bool {
        models.contains { FileDownload.bytesKept(of: Self.destination($0)) > 0 }
    }

    /// Fetches whichever of `models` aren't on disk, all at once, then calls `done` on the main
    /// queue with nil, or with what went wrong (the first failure; the others carry on).
    /// Asking for a file already coming joins that download.
    func fetch(_ models: [DownloadableModel], done: @escaping (Failure?) -> Void) {
        let missing = models.filter { !ModelCatalog.isInstalled($0) }
        guard !missing.isEmpty else { return DispatchQueue.main.async { done(nil) } }
        if let short = roomMissing(for: missing.filter { tasks[$0.file] == nil }) {
            return DispatchQueue.main.async { done(short) }
        }
        var left = missing.count
        var first: Failure?
        for model in missing {
            waiting[model.file, default: []].append { failure in
                if first == nil { first = failure }
                left -= 1
                if left == 0 { done(first) }
            }
            guard tasks[model.file] == nil else { continue }
            let kept = FileDownload.bytesKept(of: Self.destination(model))
            jobs[model.file] = Job(model: model, received: kept)
            Log.write("download: \(model.file) started" + (kept > 0 ? ", \(kept) bytes already here" : ""))
            var task: FileDownload?
            task = FileDownload(url: model.url, to: Self.destination(model), bytes: model.bytes, sha256: model.sha256,
                                onProgress: { [weak self] received, phase in
                // A cancelled one may still have something to say while another takes its place.
                guard let self, self.tasks[model.file] === task else { return }
                self.jobs[model.file] = Job(model: model, received: received, phase: phase)
            }, onDone: { [weak self] result in
                defer { task = nil }
                guard let self, self.tasks[model.file] === task else { return }
                switch result {
                case .success: self.finish(model.file, nil)
                case let .failure(failure): self.finish(model.file, Self.explain(failure, model))
                }
            })
            tasks[model.file] = task
            task?.start()
        }
    }

    /// Stops the download and deletes what had arrived; whoever waits for it hears that it was
    /// cancelled.
    func cancel(_ models: [DownloadableModel]) {
        for model in models { tasks[model.file]?.cancel() }
    }

    private static func explain(_ failure: FileDownload.Failure, _ model: DownloadableModel) -> Failure {
        let message: String
        switch failure {
        case .cancelled: message = tr("Descarga cancelada", "Download cancelled")
        case let .http(status): message = tr("La descarga de \(model.title) no salió bien (HTTP \(status))", "The download of \(model.title) went wrong (HTTP \(status))")
        case .damaged: message = tr("\(model.title) llegó dañado; vuelve a probar", "\(model.title) arrived damaged; try again")
        case let .network(why): message = tr("No se pudo descargar: \(why)", "Couldn't download: \(why)")
        case let .disk(why): message = tr("No se pudo guardar el modelo: \(why)", "Couldn't save the model: \(why)")
        }
        return Failure(message: message, cancelled: failure == .cancelled)
    }

    /// Says so when the disk can't take them, rather than failing half way through.
    private func roomMissing(for models: [DownloadableModel]) -> Failure? {
        let folder = EngineLocator.modelsFolder
        let needed = models.reduce(Int64(0)) { $0 + $1.bytes - FileDownload.bytesKept(of: Self.destination($1)) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard needed > 0,
              let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                  .volumeAvailableCapacityForImportantUsage,
              free < needed + 500_000_000 else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
        return Failure(message: tr("No hay espacio en el disco: el modelo ocupa \(size)", "Not enough disk space: the model takes \(size)"),
                       cancelled: false)
    }

    private func finish(_ file: String, _ failure: Failure?) {
        tasks[file] = nil
        jobs[file] = nil
        if let failure, !failure.cancelled { Log.error("download: \(file) failed: \(failure.message)") } else { Log.write("download: \(file) \(failure == nil ? "done" : "cancelled")") }
        for done in waiting.removeValue(forKey: file) ?? [] { done(failure) }
    }
}
