import Foundation

/// The logs in ~/Library/Logs: where they are, how a line is written and how to read them back.
/// The app writes them; `musita-mcp` reads them for an assistant.
public enum AppLog: String, CaseIterable {
    /// What the app does and what goes wrong.
    case app
    /// What transcribe.cpp (Cohere) says; rewritten each time the engine loads.
    case engine
    /// What git and the build script print; rewritten on each update.
    case update

    public var url: URL {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        switch self {
        case .app: return folder.appendingPathComponent("Musita.log")
        case .engine: return folder.appendingPathComponent("Musita-engine.log")
        case .update: return folder.appendingPathComponent("Musita-update.log")
        }
    }

    /// Where a full log goes when a new one is started.
    public static func previous(of url: URL) -> URL { url.appendingPathExtension("1") }

    private static let errorMark = "ERROR "

    /// A line as it goes in the file.
    public static func line(_ message: String, isError: Bool = false, date: Date = Date()) -> String {
        "\(date.formatted(.iso8601)) \(isError ? errorMark : "")\(message)\n"
    }

    public struct Entry: Equatable {
        /// Nil in the logs whose lines have none.
        public var date: Date?
        public var text: String
        public var isError: Bool
    }

    /// Everything in the log at `url` and in the one before it, oldest first. Never writes.
    public static func entries(at url: URL) throws -> [Entry] {
        try [previous(of: url), url].filter { FileManager.default.fileExists(atPath: $0.path) }
            .flatMap { entries(in: String(decoding: try Data(contentsOf: $0), as: UTF8.self)) }
    }

    static func entries(in text: String) -> [Entry] {
        var entries: [Entry] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2, let date = try? Date(String(parts[0]), strategy: .iso8601) {
                let isError = parts[1].hasPrefix(errorMark)
                entries.append(Entry(date: date, text: String(isError ? parts[1].dropFirst(errorMark.count) : parts[1]), isError: isError))
            } else if let last = entries.last, last.date != nil {
                // The rest of a message with several lines.
                entries[entries.count - 1].text += "\n" + line
            } else {
                entries.append(Entry(date: nil, text: String(line), isError: false))
            }
        }
        return entries
    }
}
