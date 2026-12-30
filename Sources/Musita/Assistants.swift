import AppKit
import DictationCore

/// The AI assistants on this Mac that can start Musita's MCP server (`musita-mcp`, inside the
/// app) by themselves, once it is in their configuration file.
enum Assistant: String, CaseIterable, Identifiable {
    /// The ChatGPT app, which shares its file with Codex.
    case chatGPT
    case claude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chatGPT: return "ChatGPT"
        case .claude: return "Claude"
        }
    }

    private var bundleIDs: [String] {
        switch self {
        case .chatGPT: return ["com.openai.codex", "com.openai.chat"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        }
    }

    private var format: AssistantConfig.Format { self == .chatGPT ? .toml : .json }

    var configURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .chatGPT: return home.appendingPathComponent(".codex/config.toml")
        case .claude: return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        }
    }

    var isInstalled: Bool {
        bundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            || FileManager.default.fileExists(atPath: configURL.path)
    }

    /// Whether its file starts this app's server, and not one in a copy of Musita since moved.
    var isConnected: Bool {
        (try? String(contentsOf: configURL, encoding: .utf8)).flatMap { AssistantConfig.command(in: $0, format) } == Self.server.path
    }

    func connect() throws { try edit { try AssistantConfig.adding(Self.server.path, to: $0, format) } }

    func disconnect() throws { try edit { AssistantConfig.removing(from: $0, format) } }

    /// One that was connected when the app had its former name stays connected.
    static func adoptFormerName() {
        for assistant in allCases {
            guard let text = try? String(contentsOf: assistant.configURL, encoding: .utf8),
                  let renamed = AssistantConfig.renamingFormer(in: text, assistant.format, command: server.path) else { continue }
            do { try assistant.edit { _ in renamed } } catch {
                Log.error("assistants: \(assistant.rawValue) still has the former name: \(error.localizedDescription)")
            }
        }
    }

    private func edit(_ change: (String) throws -> String) throws {
        // A file kept elsewhere through a link is changed where it is.
        let url = configURL.resolvingSymlinksInPath(), files = FileManager.default
        let exists = files.fileExists(atPath: url.path)
        let text = exists ? try String(contentsOf: url, encoding: .utf8) : ""
        // These files can hold keys: they stay as private as they were.
        let permissions = try exists ? files.attributesOfItem(atPath: url.path)[.posixPermissions] : 0o600
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try change(text).write(to: url, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: url.path)
        Log.write("assistants: \(rawValue) \(isConnected ? "connected" : "disconnected")")
    }

    /// The server inside this app.
    static let server = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/musita-mcp")

    /// For Claude Code, whose own command does it; other assistants take the path at its end.
    static var claudeCodeCommand: String {
        "claude mcp add --scope user musita -- '\(server.path.replacingOccurrences(of: "'", with: #"'\''"#))'"
    }
}
