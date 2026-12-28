import Foundation

/// Appends timestamped lines to ~/Library/Logs/Musita.log. At 1 MB the log moves to
/// Musita.log.1 (replacing the previous one) and starts over, so it never takes more than 2 MB.
/// Dictated text is never logged, only its length and timings.
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Musita.log")
    /// What transcribe.cpp (Cohere) says; rewritten each time the engine loads.
    static let engineURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Musita-engine.log")

    private static let maxBytes: UInt64 = 1 << 20
    private static let queue = DispatchQueue(label: "musita.log")
    // Only touched on `queue`.
    nonisolated(unsafe) private static var handle: FileHandle? = open()

    /// For the commands that run next to the app, whose file it is: they print their lines instead.
    nonisolated(unsafe) static var prints = false

    static func write(_ message: String) {
        let line = "\(Date().formatted(.iso8601)) \(message)\n"
        queue.async {
            if prints { return FileHandle.standardOutput.write(Data(line.utf8)) }
            if let size = try? handle?.offset(), size >= maxBytes { rotate() }
            handle?.write(Data(line.utf8))
        }
    }

    /// Waits for the lines already written to reach the file.
    static func flush() { queue.sync {} }

    private static func open() -> FileHandle? {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        return handle
    }

    private static func rotate() {
        try? handle?.close()
        let previous = url.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: url, to: previous)
        handle = open()
    }
}
