import Foundation

/// Something an AI assistant can ask Musita to do.
public struct MCPTool {
    public typealias Arguments = [String: Any]

    public let name: String
    public let title: String
    /// What the assistant reads to know when to use it.
    public let description: String
    /// JSON Schema of each argument.
    public let properties: [String: [String: Any]]
    public let required: [String]
    /// Whether it changes anything, for clients to ask the user first.
    public let changes: Bool
    /// Returns the text the assistant gets. What it throws is told to the assistant too.
    public let run: (Arguments) throws -> String

    public init(name: String, title: String, description: String, properties: [String: [String: Any]],
                required: [String] = [], changes: Bool = false, run: @escaping (Arguments) throws -> String) {
        self.name = name
        self.title = title
        self.description = description
        self.properties = properties
        self.required = required
        self.changes = changes
        self.run = run
    }
}

/// The Model Context Protocol, as much of it as a server that only offers tools needs: JSON-RPC,
/// one message per line. It is written out here because the official Swift SDK needs macOS 15.
///
/// It speaks the revisions that start with `initialize`. Clients of the later, stateless ones
/// fall back to it when `server/discover` comes back as an unknown method.
public final class MCPServer {
    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    private let version: String
    private let instructions: String
    private let tools: [MCPTool]

    public init(version: String, instructions: String, tools: [MCPTool]) {
        self.version = version
        self.instructions = instructions
        self.tools = tools
    }

    /// The reply to one message, or nil when it takes none. Safe to call from several threads:
    /// a tool can take a while, and other messages shouldn't wait for it.
    public func reply(to line: Data) -> Data? {
        guard let message = try? JSONSerialization.jsonObject(with: line) else {
            return encode(["id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let request = message as? [String: Any], let method = request["method"] as? String else {
            // An answer to something never asked, or not a request at all.
            if let other = message as? [String: Any], other["result"] != nil || other["error"] != nil { return nil }
            return encode(["id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]])
        }
        // Without an id it is a notification: nothing to say back.
        guard let id = request["id"], !(id is NSNull) else { return nil }
        let parameters = request["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = parameters["protocolVersion"] as? String ?? ""
            return encode(["id": id, "result": [
                "protocolVersion": Self.versions.contains(asked) ? asked : Self.versions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "musita", "title": "Musita", "version": version],
                "instructions": instructions,
            ] as [String: Any]])
        case "ping":
            return encode(["id": id, "result": [String: Any]()])
        case "tools/list":
            return encode(["id": id, "result": ["tools": tools.map(describe)]])
        case "tools/call":
            guard let name = parameters["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                return encode(["id": id, "error": ["code": -32602, "message": "Unknown tool"]])
            }
            return encode(["id": id, "result": call(tool, parameters["arguments"] as? [String: Any] ?? [:])])
        default:
            return encode(["id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    private func call(_ tool: MCPTool, _ arguments: MCPTool.Arguments) -> [String: Any] {
        do {
            if let missing = tool.required.first(where: { arguments[$0] == nil || arguments[$0] is NSNull }) {
                throw EngineError("missing argument '\(missing)'")
            }
            return ["content": [["type": "text", "text": try tool.run(arguments)]], "isError": false]
        } catch {
            return ["content": [["type": "text", "text": error.localizedDescription]], "isError": true]
        }
    }

    private func describe(_ tool: MCPTool) -> [String: Any] {
        ["name": tool.name, "title": tool.title, "description": tool.description,
         "inputSchema": ["type": "object", "properties": tool.properties, "required": tool.required, "additionalProperties": false] as [String: Any],
         // Where nothing on the Mac changes, clients needn't ask each time.
         "annotations": ["title": tool.title, "readOnlyHint": !tool.changes, "destructiveHint": tool.changes, "idempotentHint": !tool.changes, "openWorldHint": false] as [String: Any]]
    }

    private func encode(_ body: [String: Any]) -> Data? {
        var message = body
        message["jsonrpc"] = "2.0"
        return try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
