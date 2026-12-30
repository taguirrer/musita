import DictationCore
import Engines
import Foundation

// Musita for AI assistants: an MCP server over standard input and output that ChatGPT, Claude
// and others start by themselves. It lets them read the transcripts of the meetings recorded
// with Musita, transcribe audio files on this Mac and, if the user allows it in Settings, read the
// dictations, the dictionary, the settings, the log and the clipboard history, or ask the open app to change things. No
// network; it changes nothing on disk itself.
//
// It ships inside the app but is a program of its own: it works with the app closed, and an
// update that restarts the app doesn't cut off the assistant.

/// The app's preferences. Inside its bundle this program shares them (they go by bundle
/// identifier).
enum AppSettings {
    private static let identifier = "io.github.taguirrer.musita"
    static let defaults = Bundle.main.bundleIdentifier == identifier ? .standard : UserDefaults(suiteName: identifier) ?? .standard

    private static func string(_ key: String) -> String? {
        defaults.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var engine: EngineChoice { EngineChoice(rawValue: string(SettingKey.engine) ?? "") ?? .automatic }
    static var whisperModel: String? { string(SettingKey.whisperModel) }
    static var language: String? { string(SettingKey.language) }
    static var cleanUp: Bool { defaults.object(forKey: SettingKey.cleanUp) as? Bool ?? true }
    static var retention: HistoryStore.Retention { string(SettingKey.history).flatMap(HistoryStore.Retention.init) ?? .forever }
    static var keepsHistory: Bool { retention != .off }
    /// Asked at each call: turning it off counts at once.
    static var assistantsReadMore: Bool { defaults.bool(forKey: SettingKey.assistantsReadMore) }
    static var assistantsReadClipboard: Bool { defaults.bool(forKey: SettingKey.assistantsReadClipboard) }
    static var assistantsControl: Bool { defaults.bool(forKey: SettingKey.assistantsControl) }
    static var dictionaries: [URL] {
        [EngineLocator.supportFolder.appendingPathComponent("Dictionary.md")]
            + (defaults.stringArray(forKey: SettingKey.extraDictionaries) ?? []).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }
}

// Only replies may go to standard output; whatever a library prints goes to standard error.
let output = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: false)
dup2(STDERR_FILENO, STDOUT_FILENO)
signal(SIGPIPE, SIG_IGN)

let historyURL = ProcessInfo.processInfo.environment["MUSITA_HISTORY"].map { URL(fileURLWithPath: $0) }
    ?? EngineLocator.supportFolder.appendingPathComponent("History.json")
let server = MCPServer(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
                       instructions: Tools.instructions,
                       tools: Tools(history: historyURL).all)

let writing = NSLock()
let calls = DispatchQueue(label: "musita.mcp.calls", attributes: .concurrent)
let underWay = DispatchGroup()
while let line = readLine() {
    guard !line.isEmpty else { continue }
    // Side by side: a transcription can keep one waiting for most of a minute.
    calls.async(group: underWay) {
        guard var reply = server.reply(to: Data(line.utf8)) else { return }
        reply.append(0x0A)
        writing.withLock { try? output.write(contentsOf: reply) }
    }
}
// The assistant closed the connection. What was asked just before still gets its answer.
_ = underWay.wait(timeout: .now() + 1)
// Not `exit`: its clean-up has ggml abort when a model is still on the GPU, and one may be loading
// or in use, so it can't be freed first. Nothing is left to save, and the system takes it all back.
_exit(0)
