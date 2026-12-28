import Foundation

/// Adds Musita's MCP server to an assistant's configuration file, and takes it out, leaving the
/// rest of the file as it was.
public enum AssistantConfig {
    static let name = "musita"

    public enum Format {
        /// `~/.codex/config.toml`, which the ChatGPT app and Codex share.
        case toml
        /// Claude's `claude_desktop_config.json`.
        case json
    }

    /// The program the file starts for Musita; nil when it isn't in it.
    public static func command(in text: String, _ format: Format) -> String? { command(of: name, in: text, format) }

    /// The file with the server the app added under its former name now under this one and started
    /// from `command`, keeping what the user allowed it. Nil when there is nothing to change.
    public static func renamingFormer(in text: String, _ format: Format, command new: String) -> String? {
        let former = FormerName.server
        guard let old = command(of: former, in: text, format), old.hasSuffix("/" + FormerName.serverProgram) else { return nil }
        guard command(in: text, format) == nil else { return removing(former, from: text, format) }
        switch format {
        case .toml:
            var lines = text.components(separatedBy: "\n")
            for table in tables(of: former, in: lines) {
                let header = table.lines.lowerBound
                if let place = lines[header].range(of: former) { lines[header].replaceSubrange(place, with: name) }
                guard table.isMain else { continue }
                for index in table.lines where lines[index].range(of: #"^\s*command\s*="#, options: .regularExpression) != nil {
                    lines[index] = "command = \(quoted(new))"
                }
            }
            return lines.joined(separator: "\n")
        case .json:
            guard var root = try? object(text), var servers = root["mcpServers"] as? [String: Any],
                  var server = servers.removeValue(forKey: former) as? [String: Any] else { return nil }
            server["command"] = new
            servers[name] = server
            root["mcpServers"] = servers
            return try? write(root)
        }
    }

    private static func command(of name: String, in text: String, _ format: Format) -> String? {
        switch format {
        case .toml:
            let lines = text.components(separatedBy: "\n")
            guard let table = tables(of: name, in: lines).first(where: { $0.isMain }) else { return nil }
            for line in lines[table.lines] {
                let sides = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard sides.count == 2, sides[0] == "command" else { continue }
                return (try? JSONSerialization.jsonObject(with: Data(sides[1].utf8), options: .fragmentsAllowed)) as? String
                    ?? sides[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
            return ""
        case .json:
            guard let servers = (try? object(text))?["mcpServers"] as? [String: Any],
                  let server = servers[name] as? [String: Any] else { return nil }
            return server["command"] as? String ?? ""
        }
    }

    /// The file with Musita in it, started from `command`.
    public static func adding(_ command: String, to text: String, _ format: Format) throws -> String {
        switch format {
        case .toml:
            guard text.range(of: #"(?m)^\s*mcp_servers\s*="#, options: .regularExpression) == nil else {
                throw EngineError(tr("config.toml define mcp_servers de una forma que Musita no sabe editar", "config.toml defines mcp_servers in a way Musita can't edit"))
            }
            var rest = removing(from: text, .toml)
            while rest.hasSuffix("\n") { rest.removeLast() }
            // A long recording is answered in waits of under a minute, the default limit; this
            // leaves room for loading the model.
            let table = "[mcp_servers.\(name)]\ncommand = \(quoted(command))\ntool_timeout_sec = 120\n"
            return rest.isEmpty ? table : rest + "\n\n" + table
        case .json:
            var root = try object(text)
            guard root["mcpServers"] == nil || root["mcpServers"] is [String: Any] else { throw unreadable }
            var servers = root["mcpServers"] as? [String: Any] ?? [:]
            servers[name] = ["command": command]
            root["mcpServers"] = servers
            return try write(root)
        }
    }

    /// The file without Musita. One that can't be read comes back as it was.
    public static func removing(from text: String, _ format: Format) -> String { removing(name, from: text, format) }

    private static func removing(_ name: String, from text: String, _ format: Format) -> String {
        switch format {
        case .toml:
            var lines = text.components(separatedBy: "\n")
            for table in tables(of: name, in: lines).reversed() { lines.removeSubrange(table.lines) }
            return lines.joined(separator: "\n")
        case .json:
            guard var root = try? object(text), var servers = root["mcpServers"] as? [String: Any], servers[name] != nil else { return text }
            servers[name] = nil
            root["mcpServers"] = servers
            return (try? write(root)) ?? text
        }
    }

    // MARK: TOML

    /// Musita's tables: its own, and those under it, where the assistant keeps what the user
    /// allowed (`[mcp_servers.musita.tools.…]`).
    private static func tables(of name: String, in lines: [String]) -> [(lines: Range<Int>, isMain: Bool)] {
        var found: [(lines: Range<Int>, isMain: Bool)] = []
        var start: (line: Int, isMain: Bool)?
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), let end = trimmed.firstIndex(of: "]") else { continue }
            if let start { found.append((start.line..<index, start.isMain)) }
            let header = trimmed[..<end].filter { !"[\"' \t".contains($0) }
            let main = "mcp_servers.\(name)"
            start = header == main ? (index, true) : header.hasPrefix(main + ".") ? (index, false) : nil
        }
        if let start { found.append((start.line..<lines.count, start.isMain)) }
        return found
    }

    /// JSON's escapes are all valid in a TOML string.
    private static func quoted(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\(text)\""
    }

    // MARK: JSON

    private static var unreadable: EngineError {
        EngineError(tr("el archivo de configuración no se puede leer, no se ha tocado", "the configuration file can't be read, so it wasn't touched"))
    }

    private static func object(_ text: String) throws -> [String: Any] {
        if text.allSatisfy(\.isWhitespace) { return [:] }
        guard let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { throw unreadable }
        return root
    }

    private static func write(_ root: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
