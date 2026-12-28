import Foundation

/// A program the app runs and may have to stop at once, whose output is read a line at a time.
/// What it writes among its errors is thrown away: it may quote what was said.
final class Helper {
    struct Failure: LocalizedError {
        let what: String
        var errorDescription: String? { what }
    }

    private let process = Process()
    private let lock = NSLock()
    private var stopped = false

    /// Only what the program needs of the app's own surroundings: the user's settings for pip, uv
    /// or Python aren't meant for it.
    static func environment(_ more: [String: String] = [:]) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var kept = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        for name in ["HOME", "USER", "TMPDIR", "LANG", "HTTPS_PROXY", "https_proxy", "NO_PROXY", "no_proxy"] { kept[name] = own[name] }
        return kept.merging(more) { $1 }
    }

    init(_ program: URL, _ arguments: [String], environment: [String: String] = Helper.environment(), folder: URL? = nil) {
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
    }

    /// Runs it to its end, blocking this thread.
    /// - Parameters:
    ///   - feed: writes its input through the function it is given, which throws if the program ends.
    ///   - onLine: each line it prints, on another thread.
    func run(feed: ((_ write: (Data) throws -> Void) throws -> Void)? = nil, onLine: @escaping (String) -> Void = { _ in }) throws {
        let output = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = feed == nil ? FileHandle.nullDevice : input
        // Writing to a program that is gone would end the app too.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            try process.run()
        }
        let read = DispatchGroup()
        read.enter()
        DispatchQueue.global(qos: .utility).async {
            var rest = Data()
            while case let more = output.fileHandleForReading.availableData, !more.isEmpty {
                rest.append(more)
                while let end = rest.firstIndex(of: 10) {
                    onLine(String(decoding: rest[rest.startIndex..<end], as: UTF8.self))
                    rest = Data(rest[(end + 1)...])
                }
            }
            read.leave()
        }
        var isGone = false
        var unfed: Error?
        do {
            try feed? { data in
                do { try input.fileHandleForWriting.write(contentsOf: data) } catch { isGone = true; throw error }
            }
        } catch {
            // If it ends before it has read everything, its status says more than the broken pipe.
            // But with only part of its input it mustn't go on as if that were all.
            if !isGone { unfed = error; kill(process.processIdentifier, SIGKILL) }
        }
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        read.wait()
        if lock.withLock({ stopped }) { throw CancellationError() }
        if let unfed { throw unfed }
        guard process.terminationStatus == 0 else {
            throw Failure(what: "\(process.executableURL?.lastPathComponent ?? "") exit \(process.terminationStatus)")
        }
    }

    /// Ends it on the spot, or keeps it from starting. `run` throws `CancellationError`.
    func stop() {
        lock.withLock {
            stopped = true
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
