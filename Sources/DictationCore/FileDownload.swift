import CryptoKit
import Foundation

/// Fetches one big file whose size and checksum are known beforehand. What has arrived is kept in
/// `<file>.part` next to where the file goes, so a dropped connection, or the app quitting, costs
/// nothing: the next try asks the server only for the rest. The file appears under its own name
/// only once its checksum is right.
///
/// `onProgress` and `onDone` are called on the main queue.
public final class FileDownload: NSObject {
    public enum Phase: Equatable {
        case downloading
        /// There is no connection, or it broke; it goes on by itself when it's back.
        case waiting
        /// All here; its checksum is being worked out.
        case checking
    }

    public enum Failure: Error, Equatable {
        case cancelled
        /// The server answered with this status.
        case http(Int)
        /// What arrived isn't the file. It was deleted.
        case damaged
        /// The connection kept failing. What had arrived is kept for the next try.
        case network(String)
        /// It couldn't be written.
        case disk(String)
    }

    private let url: URL
    private let destination: URL
    private let bytes: Int64
    private let sha256: String
    private let configuration: URLSessionConfiguration
    /// Seconds before each new try after the connection breaks. Data arriving starts them again.
    private let pauses: [Double]
    private let onProgress: (Int64, Phase) -> Void
    private let onDone: (Result<Void, Failure>) -> Void

    private let lock = NSLock()
    private var cancelled = false

    // Everything below is only touched on `queue`, which is also where the session calls back.
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var tries = 0
    private var ended = false
    private var reported = Date.distantPast
    /// Keeps the Mac from falling asleep half way.
    private var activity: NSObjectProtocol?

    public init(url: URL, to destination: URL, bytes: Int64, sha256: String,
                configuration: URLSessionConfiguration = .ephemeral, pauses: [Double] = [1, 2, 4, 8, 15, 30],
                onProgress: @escaping (Int64, Phase) -> Void, onDone: @escaping (Result<Void, Failure>) -> Void) {
        self.url = url
        self.destination = destination
        self.bytes = bytes
        self.sha256 = sha256.lowercased()
        self.configuration = configuration
        self.pauses = pauses
        self.onProgress = onProgress
        self.onDone = onDone
    }

    /// Where a file going to `destination` is kept until it is whole.
    public static func part(of destination: URL) -> URL { destination.appendingPathExtension("part") }

    /// How much of the file going to `destination` is here from before.
    public static func bytesKept(of destination: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: part(of: destination).path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    public func start() {
        queue.addOperation { self.begin() }
    }

    /// Stops for good and deletes what had arrived.
    public func cancel() {
        lock.withLock { cancelled = true }
        queue.addOperation {
            guard !self.ended else { return }
            self.dropPart()
            self.end(.failure(.cancelled))
        }
    }

    private var part: URL { Self.part(of: destination) }
    private var isCancelled: Bool { lock.withLock { cancelled } }

    private func begin() {
        guard !ended, session == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Downloading \(destination.lastPathComponent)")
        configuration.waitsForConnectivity = true
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return end(.failure(.disk(error.localizedDescription)))
        }
        ask()
    }

    /// Asks for what is missing.
    private func ask() {
        guard !ended else { return }
        received = Self.bytesKept(of: destination)
        if received > bytes {
            dropPart()
            received = 0
        }
        if received == bytes { return check() }
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if received > 0 { request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        report(.downloading, always: true)
        task = session?.dataTask(with: request)
        task?.resume()
    }

    private func askAgain(after failure: Failure) {
        letGo()
        guard tries < pauses.count else { return end(.failure(failure)) }
        report(.waiting, always: true)
        let pause = pauses[tries]
        tries += 1
        DispatchQueue.global().asyncAfter(deadline: .now() + pause) { [weak self] in
            self?.queue.addOperation { self?.ask() }
        }
    }

    private func check() {
        letGo()
        report(.checking, always: true)
        do {
            guard let sum = try Self.sha256(of: part, while: { !self.isCancelled }) else { return }  // `cancel` ends it
            guard sum == sha256 else {
                dropPart()
                return end(.failure(.damaged))
            }
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: part, to: destination)
            end(.success(()))
        } catch {
            end(.failure(.disk(error.localizedDescription)))
        }
    }

    /// The file's SHA-256 in hexadecimal, or nil if `goOn` turned false meanwhile.
    static func sha256(of file: URL, while goOn: () -> Bool = { true }) throws -> String? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var more = true
        while more {
            guard goOn() else { return nil }
            try autoreleasepool {
                let data = try handle.read(upToCount: 4 << 20) ?? Data()
                hash.update(data: data)
                more = !data.isEmpty
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func report(_ phase: Phase, always: Bool = false) {
        // A few times a second, not per packet.
        guard always || Date().timeIntervalSince(reported) >= 0.2 else { return }
        reported = Date()
        let received = received
        DispatchQueue.main.async { self.onProgress(received, phase) }
    }

    /// Drops the request under way; whatever else it has to say is ignored.
    private func letGo() {
        let old = task
        task = nil
        old?.cancel()
        try? handle?.close()
        handle = nil
    }

    private func dropPart() {
        letGo()
        try? FileManager.default.removeItem(at: part)
    }

    private func end(_ result: Result<Void, Failure>) {
        guard !ended else { return }
        ended = true
        letGo()
        session?.invalidateAndCancel()
        session = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        DispatchQueue.main.async { self.onDone(result) }
    }
}

extension FileDownload: URLSessionDataDelegate {
    public func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        if task === self.task { report(.waiting, always: true) }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === task else { return completionHandler(.cancel) }
        let answer = response as? HTTPURLResponse
        let status = answer?.statusCode ?? 0
        switch status {
        case 200:
            received = 0  // the whole file, whatever was asked for
        case 206 where answer?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(received)-") == true:
            break
        case 408, 429, 500...599:
            completionHandler(.cancel)
            return askAgain(after: .http(status))
        default:
            completionHandler(.cancel)
            if status == 206 || status == 416 { dropPart() }  // what is here doesn't fit what the server has
            return end(.failure(.http(status)))
        }
        do {
            if !FileManager.default.fileExists(atPath: part.path) { try Data().write(to: part) }
            let handle = try FileHandle(forWritingTo: part)
            try handle.truncate(atOffset: UInt64(received))
            self.handle = handle
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
            end(.failure(.disk(error.localizedDescription)))
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task, let handle else { return }
        guard received + Int64(data.count) <= bytes else {
            dropPart()
            return end(.failure(.damaged))
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            // Most likely a full disk: give the room back.
            dropPart()
            return end(.failure(.disk(error.localizedDescription)))
        }
        received += Int64(data.count)
        tries = 0
        report(.downloading)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        if received == bytes { return check() }
        askAgain(after: .network(error?.localizedDescription ?? URLError(.networkConnectionLost).localizedDescription))
    }
}
