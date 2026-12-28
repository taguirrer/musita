import Foundation

/// Reads what Claude Code writes down of a session as it goes (`~/.claude/projects/*/*.jsonl`, one
/// JSON object per line) to find a message the user has just sent and the answer to it. The format
/// is Claude Code's own and undocumented, so everything known about it is here: a line that isn't
/// understood is skipped, and at worst no answer is found.
public struct ClaudeReplies {
    public enum Event: Equatable, Sendable {
        /// Claude has finished: its last message, in Markdown.
        case reply(String)
        /// Claude asks something with options on the screen, and waits.
        case question(String)
        /// Claude proposes a plan, and waits for it to be approved on the screen.
        case plan
        /// The user stopped Claude.
        case interrupted
    }

    /// The message was given to Claude: from here on, what it answers is about it.
    public private(set) var isDelivered = false
    /// The message is in this session, though Claude may still be busy with an earlier one.
    public private(set) var isFound = false
    /// How much the message found is like the one sent, and how long after it was written down.
    private(set) var match: (likeness: Double, delay: TimeInterval) = (0, .infinity)

    /// The session's name, as the Claude app shows it.
    public private(set) var title: String?

    private let sent: Set<String>
    private let since: Date
    /// The text of Claude's message under way, which comes in several lines.
    private var message: (id: String, text: String)?
    /// Claude's last message is whole, unless another line says it goes on.
    private var finished: String?

    /// - Parameters:
    ///   - text: what the user sent; empty when it isn't known.
    ///   - since: when. Earlier lines are another conversation.
    public init(sent text: String, since: Date) {
        sent = Self.words(text)
        self.since = since
    }

    /// Takes the next line of the file.
    /// - Returns: what happened, if it matters. An answer is only told by `settle`.
    public mutating func read(_ line: Substring) -> Event? {
        guard let entry = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              entry["isSidechain"] as? Bool != true, let type = entry["type"] as? String else { return nil }
        switch type {
        case "queue-operation":
            if entry["operation"] as? String == "enqueue", let text = entry["content"] as? String, isOurs(text, entry) { isFound = true }
        case "attachment":
            // Sent while Claude was busy, and handed to it without waiting for the turn to end.
            if let attachment = entry["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command",
               isOurs(Self.text(attachment["prompt"]), entry) { deliver() }
        case "user":
            return readUser(entry)
        case "assistant":
            return readAssistant(entry)
        case "custom-title":
            if let name = entry["customTitle"] as? String, !name.isEmpty { title = name }
        default:
            break
        }
        return nil
    }

    /// Call once every line written so far has been read, a moment after the last time: the answer,
    /// if Claude's last message ended its turn. Each is told once.
    public mutating func settle() -> Event? {
        guard isDelivered, let text = finished else { return nil }
        finished = nil
        message = nil
        return .reply(text)
    }

    private mutating func readUser(_ entry: [String: Any]) -> Event? {
        guard entry["isMeta"] as? Bool != true, entry["isCompactSummary"] as? Bool != true else { return nil }
        let content = (entry["message"] as? [String: Any])?["content"], text = Self.text(content)
        if text.hasPrefix("[Request interrupted by user") {
            finished = nil
            return isDelivered ? .interrupted : nil
        }
        if isOurs(text, entry) { deliver() }
        return nil
    }

    private mutating func readAssistant(_ entry: [String: Any]) -> Event? {
        guard isDelivered, let said = entry["message"] as? [String: Any], let id = said["id"] as? String else { return nil }
        let blocks = said["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        let before = message?.id == id ? message?.text ?? "" : ""
        let whole = before.isEmpty || text.isEmpty ? before + text : before + "\n" + text
        message = (id, whole)
        let isOver = said["stop_reason"] as? String == "end_turn" || entry["isApiErrorMessage"] as? Bool == true
        finished = isOver && !whole.isEmpty ? whole : nil

        for block in blocks where block["type"] as? String == "tool_use" {
            switch block["name"] as? String {
            case "AskUserQuestion": return Self.question(block["input"]).map(Event.question)
            case "ExitPlanMode": return .plan
            default: break
            }
        }
        return nil
    }

    private mutating func deliver() {
        isFound = true
        isDelivered = true
        message = nil
        finished = nil
    }

    /// Whether a message in the file is the one sent. Not letter by letter: the app may wrap a
    /// pasted text, and the user may have touched it up by hand.
    private mutating func isOurs(_ text: String, _ entry: [String: Any]) -> Bool {
        guard let time = Self.time(entry["timestamp"]), time >= since.addingTimeInterval(-1) else { return false }
        if let kind = (entry["origin"] as? [String: Any])?["kind"] as? String, kind != "human" { return false }
        guard !text.isEmpty else { return false }
        let likeness = sent.isEmpty ? 1 : Double(sent.intersection(Self.words(text)).count) / Double(sent.count)
        // Of three words, all: "súbelo a main" and "súbela a main" may go to two sessions.
        guard likeness >= 0.8 else { return false }
        if !isFound { match = (likeness, time.timeIntervalSince(since)) }
        return true
    }

    /// The questions and, after each, its options.
    private static func question(_ input: Any?) -> String? {
        let questions = (input as? [String: Any])?["questions"] as? [[String: Any]] ?? []
        let lines = questions.compactMap { question -> String? in
            guard let text = question["question"] as? String else { return nil }
            let options = (question["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
            return options.isEmpty ? text : text + "\n" + options.enumerated().map { "\($0.offset + 1). \($0.element)." }.joined(separator: "\n")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// The text of a message, which is a string or a list of blocks.
    private static func text(_ content: Any?) -> String {
        if let text = content as? String { return text }
        return (content as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined(separator: "\n")
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private static func time(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// Follows the sessions' files from the moment a message is sent: finds the one it is in, and then
/// reads that one as it grows. Off the main thread, one caller at a time.
public final class ClaudeSessionReader {
    /// A session is looked for this long; after that the message isn't in any.
    public static let patience: TimeInterval = 20

    private let folder: URL
    private let text: String
    private let since: Date
    private var candidates: [URL: Tail] = [:]
    private var chosen: Tail?

    public private(set) var isLost = false
    public var isFound: Bool { chosen != nil }
    /// The session the message is in.
    public var file: URL? { chosen?.file }
    public var isDelivered: Bool { chosen?.replies.isDelivered ?? false }
    public var title: String? { chosen?.replies.title }

    /// - Parameter folder: where Claude Code keeps its sessions, a folder per project.
    public init(sent text: String, since: Date = Date(), folder: URL = ClaudeSessionReader.folder) {
        self.text = text
        self.since = since
        self.folder = folder
    }

    public static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")

    /// Reads what is new. Call it about twice a second.
    public func poll(now: Date = Date()) -> [ClaudeReplies.Event] {
        if let chosen { return chosen.read() }
        guard !isLost else { return [] }
        for file in recent() where candidates[file] == nil { candidates[file] = Tail(file, sent: text, since: since) }
        let found = candidates.values.map { (tail: $0, events: $0.read()) }.filter { $0.tail.replies.isFound }
        // The same words may have gone to two sessions: it is the one that got them right then.
        if let best = found.max(by: { one, other in
            let one = one.tail.replies.match, other = other.tail.replies.match
            return one.likeness == other.likeness ? abs(one.delay) > abs(other.delay) : one.likeness < other.likeness
        }) {
            chosen = best.tail
            candidates = [:]
            return best.events
        }
        if now.timeIntervalSince(since) > Self.patience { isLost = true }
        return []
    }

    /// The sessions written to since the message was sent.
    private func recent() -> [URL] {
        let files = FileManager.default
        let projects = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return projects.flatMap { project in
            ((try? files.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter {
                guard $0.pathExtension == "jsonl",
                      let changed = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
                return changed >= since.addingTimeInterval(-1)
            }
        }
    }

    /// One file, read from near its end on.
    private final class Tail {
        /// What was written before the file was first looked at can't be more than this, even with
        /// a picture or two in the message.
        private static let look: UInt64 = 8_000_000

        let file: URL
        private(set) var replies: ClaudeReplies
        private var position: UInt64
        /// The start of a line not written whole yet.
        private var rest = Data()
        /// Nothing was new the last time: a turn that looked over is.
        private var wasQuiet = false

        init(_ file: URL, sent: String, since: Date) {
            self.file = file
            replies = ClaudeReplies(sent: sent, since: since)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
            // It may land in the middle of a line, which is then skipped as one not understood.
            position = size > Self.look ? size - Self.look : 0
        }

        func read() -> [ClaudeReplies.Event] {
            var events: [ClaudeReplies.Event] = []
            let fresh = more()
            if fresh.isEmpty {
                if wasQuiet, let reply = replies.settle() { events.append(reply) }
                wasQuiet = true
                return events
            }
            wasQuiet = false
            rest += fresh
            while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
                rest = Data(rest[(end + 1)...])
                if let event = replies.read(line[...]) { events.append(event) }
            }
            return events
        }

        private func more() -> Data {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
            defer { try? handle.close() }
            guard (try? handle.seek(toOffset: position)) != nil, let data = try? handle.readToEnd() else { return Data() }
            position += UInt64(data.count)
            return data
        }
    }
}
