import DictationCore
import Engines
import Foundation

// Musita for AI assistants: an MCP server over standard input and output that ChatGPT, Claude
// and others start by themselves. It lets them read the transcripts of the meetings recorded
// with Musita and transcribe audio files on this Mac. No network; it changes nothing on disk.
//
// It ships inside the app but is a program of its own: it works with the app closed, and an
// update that restarts the app doesn't cut off the assistant.

/// The app's preferences. Inside its bundle this program shares them (they go by bundle
/// identifier). The names are those in the app's `Settings.Key`.
enum AppSettings {
    private static let identifier = "io.github.taguirrer.musita"
    private static let defaults = Bundle.main.bundleIdentifier == identifier ? .standard : UserDefaults(suiteName: identifier) ?? .standard

    private static func string(_ key: String) -> String? {
        defaults.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var engine: EngineChoice { EngineChoice(rawValue: string("engine") ?? "") ?? .automatic }
    static var whisperModel: String? { string("whisperModel") }
    static var language: String? { string("language") }
    static var cleanUp: Bool { defaults.object(forKey: "cleanUp") as? Bool ?? true }
    static var keepsHistory: Bool { string("historyRetention") != HistoryStore.Retention.off.rawValue }
    static var dictionaries: [URL] {
        [EngineLocator.supportFolder.appendingPathComponent("Dictionary.md")]
            + (defaults.stringArray(forKey: "extraDictionaries") ?? []).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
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
                       tools: Tools(meetings: MeetingLibrary(history: historyURL)).all)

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
