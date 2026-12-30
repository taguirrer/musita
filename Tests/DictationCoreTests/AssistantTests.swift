import AVFoundation
import Foundation
import Testing
@testable import DictationCore

/// What AI assistants get from Musita: the protocol, the transcripts and their settings files.
@Suite final class AssistantTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("assistants-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    // MARK: Protocol

    private let server = MCPServer(version: "1", instructions: "", tools: [
        MCPTool(name: "echo", title: "Echo", description: "", properties: ["text": ["type": "string"]], required: ["text"]) { arguments in
            guard let text = arguments["text"] as? String, text != "bad" else { throw EngineError("no good") }
            return text
        },
    ])

    private func ask(_ json: String) throws -> [String: Any]? {
        try server.reply(to: Data(json.utf8)).map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
    }

    @Test func handshakeKeepsAKnownVersionAndOffersTheNewestOtherwise() throws {
        for (asked, given) in [("2025-06-18", "2025-06-18"), ("2099-01-01", "2025-11-25")] {
            let reply = try ask(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"\#(asked)"}}"#)
            #expect((reply?["result"] as? [String: Any])?["protocolVersion"] as? String == given)
        }
        try #expect(ask(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        // How a client of the stateless revisions finds out it has to use the handshake.
        let probe = try ask(#"{"jsonrpc":"2.0","id":"a","method":"server/discover"}"#)
        #expect((probe?["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect(probe?["id"] as? String == "a")
    }

    @Test func callsATool() throws {
        func call(_ arguments: String) throws -> (text: String?, failed: Bool?) {
            let reply = try ask(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo","arguments":\#(arguments)}}"#)
            let result = reply?["result"] as? [String: Any]
            return ((result?["content"] as? [[String: Any]])?.first?["text"] as? String, result?["isError"] as? Bool)
        }
        try #expect(call(#"{"text":"año\n2"}"#).text == "año\n2")
        try #expect(call(#"{"text":"bad"}"#).text == "no good")
        try #expect(call(#"{"text":"bad"}"#).failed == true)
        try #expect(call("{}").failed == true)
        let listed = try ask(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)?["result"] as? [String: Any]
        #expect((listed?["tools"] as? [[String: Any]])?.first?["name"] as? String == "echo")
    }

    @Test func repliesStayOnOneLineAndBadInputIsAnError() throws {
        let reply = try #require(server.reply(to: Data(#"{"id":1,"method":"tools/call","params":{"name":"echo","arguments":{"text":"a\nb"}}}"#.utf8)))
        #expect(!reply.contains(0x0A))
        #expect((try ask("{nope")?["error"] as? [String: Any])?["code"] as? Int == -32700)
    }

    // MARK: Transcripts

    @Test func findsMeetingsAndLeavesDictationsOut() throws {
        let history = HistoryStore(url: folder.appendingPathComponent("History.json"))
        func add(_ text: String, daysAgo: Double, meeting: Bool = true) {
            var item = Dictation(date: Date(timeIntervalSinceNow: -daysAgo * 86_400), text: text, audioSeconds: 60, engine: "test")
            if meeting { item.isMeeting = true }
            history.add(item)
        }
        add("El presupuesto de Ana sube", daysAgo: 5)
        add("Hablamos de la reunión con Luis", daysAgo: 1)
        add("presupuesto dictado", daysAgo: 0, meeting: false)
        let library = HistoryLibrary(history: folder.appendingPathComponent("History.json"), of: .meetings)
        try #expect(library.all().count == 2)
        try #expect(library.find("reunion LUIS").map(\.text) == ["Hablamos de la reunión con Luis"])
        try #expect(library.find("ana presupuesto").count == 1)
        try #expect(library.find(since: Date(timeIntervalSinceNow: -2 * 86_400)).count == 1)
        try #expect(library.find(until: Date(timeIntervalSinceNow: -2 * 86_400)).count == 1)
        try #expect(HistoryLibrary(history: folder.appendingPathComponent("none.json"), of: .meetings).all() == [])
    }

    @Test func findsDictationsByAppAndLeavesMeetingsOut() throws {
        let url = folder.appendingPathComponent("History.json")
        let history = HistoryStore(url: url)
        history.add(Dictation(text: "hola", audioSeconds: 1, engine: "test", app: "WhatsApp"))
        history.add(Dictation(text: "hola a todos", audioSeconds: 1, engine: "test", app: "Mail"))
        history.add(Dictation(text: "hola sin aplicación", audioSeconds: 1, engine: "test"))
        var meeting = Dictation(text: "hola, empezamos", audioSeconds: 60, engine: "test")
        meeting.isMeeting = true
        history.add(meeting)
        let library = HistoryLibrary(history: url, of: .dictations)
        try #expect(library.all().count == 3)
        try #expect(library.find("hola", app: "whats").map(\.text) == ["hola"])
        try #expect(library.find(app: "Notes").isEmpty)
    }

    // MARK: Log

    @Test func readsBackTheLogWithItsErrors() throws {
        let url = folder.appendingPathComponent("Musita.log")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try AppLog.line("launched", date: start).write(to: AppLog.previous(of: url), atomically: true, encoding: .utf8)
        try (AppLog.line("engine: it broke\nin two lines", isError: true, date: start.addingTimeInterval(1))
            + AppLog.line("paste: pasted", date: start.addingTimeInterval(2))).write(to: url, atomically: true, encoding: .utf8)
        try #expect(AppLog.entries(at: url) == [
            AppLog.Entry(date: start, text: "launched", isError: false),
            AppLog.Entry(date: start.addingTimeInterval(1), text: "engine: it broke\nin two lines", isError: true),
            AppLog.Entry(date: start.addingTimeInterval(2), text: "paste: pasted", isError: false),
        ])
        // What git and the engine print has no times.
        #expect(AppLog.entries(in: "one line\nanother\n").map(\.text) == ["one line", "another"])
        try #expect(AppLog.entries(at: folder.appendingPathComponent("none.log")).isEmpty)
    }

    // MARK: Settings

    @Test func saysWhatEachSettingIsSetTo() throws {
        let name = "musita-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func value(_ key: String) throws -> (text: String, isStandard: Bool) {
            try #require(AppSetting.all.first { $0.key == key }).value(in: defaults)
        }
        try #expect(value(SettingKey.cleanUp) == ("on", true))
        try #expect(value(SettingKey.assistantsReadMore) == ("off", true))
        try #expect(value(SettingKey.language) == ("detected", true))
        defaults.set(false, forKey: SettingKey.cleanUp)
        defaults.set("es", forKey: SettingKey.language)
        defaults.set(AppRules([AppRule(id: "net.whatsapp.WhatsApp", name: "WhatsApp", writing: Writing(style: .casual, drawnOut: true))]).json,
                     forKey: SettingKey.appRules)
        try #expect(value(SettingKey.cleanUp) == ("off", false))
        try #expect(value(SettingKey.language) == ("es", false))
        try #expect(value(SettingKey.appRules) == ("WhatsApp: casual with drawn-out vowels", false))
    }

    /// A setting added to the app and forgotten in the list would be one an assistant never hears of.
    @Test func everySettingIsDescribedOnce() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/DictationCore/AppSettings.swift").standardizedFileURL
        let keys = try String(contentsOf: source, encoding: .utf8).matches(of: #/static let \w+ = "(\w+)"/#).map { String($0.1) }
        #expect(keys.count > 30)
        let described = AppSetting.all.map(\.key)
        #expect(Set(described).count == described.count)
        // Not settings: what the performance advice remembers, and the user's own text.
        #expect(Set(keys).subtracting(described) == [SettingKey.settledSuggestions, SettingKey.scratch])
    }

    @Test func dictationsDontPushMeetingsOut() {
        let history = HistoryStore(url: nil)
        var meeting = Dictation(text: "reunión", audioSeconds: 60, engine: "test")
        meeting.isMeeting = true
        history.add(meeting)
        for number in 0..<1005 { history.add(Dictation(text: "\(number)", audioSeconds: 1, engine: "test")) }
        #expect(history.items.count == 1001)
        #expect(history.items.last?.isMeeting == true)
        #expect(history.items.first?.text == "1004")
    }

    @Test func pagesPutTogetherAreTheWholeText() {
        let whole = (0..<500).map { "palabra\($0) 👩‍👩‍👧" }.joined(separator: " ")
        var joined = "", offset = 0
        while true {
            let page = TextPage(of: whole, from: offset, length: 100)
            #expect(page.text.count <= 100)
            joined += page.text
            offset = page.end
            if !page.hasMore { break }
        }
        #expect(joined == whole)
        #expect(TextPage(of: "corto", from: 99).text == "")
    }

    @Test func pagesStartAtALineWithItsTime() {
        let whole = (0..<40).map { "[0:00:\(10 + $0)] uno dos tres cuatro cinco" }.joined(separator: "\n")
        var joined = "", offset = 0
        while offset < whole.count {
            let page = TextPage(of: whole, from: offset, length: 200)
            #expect(page.text.hasPrefix("[0:00:"))
            joined += page.text
            offset = page.end
        }
        #expect(joined == whole)
    }

    @Test func excerptIsAroundTheWord() {
        let text = String(repeating: "relleno ", count: 100) + "presupuesto " + String(repeating: "más ", count: 100)
        let excerpt = HistoryLibrary.excerpt(of: text, around: "Presupuesto", length: 60)
        #expect(excerpt.contains("presupuesto") && excerpt.hasPrefix("…") && excerpt.hasSuffix("…"))
        #expect(HistoryLibrary.excerpt(of: "corto") == "corto")
    }

    // MARK: Files

    @Test func listsAudioOnlyAndResolvesPaths() throws {
        for name in ["Nota de voz.m4a", "clase.MP3", "foto.png"] { try Data().write(to: folder.appendingPathComponent(name)) }
        #expect(Set(try AudioFiles.list(in: folder).map(\.lastPathComponent)) == ["Nota de voz.m4a", "clase.MP3"])
        try #expect(AudioFiles.list(in: folder, matching: "voz nota").map(\.lastPathComponent) == ["Nota de voz.m4a"])
        #expect(AudioFiles.resolve("a b.m4a", in: folder).path == folder.path + "/a b.m4a")
        #expect(AudioFiles.resolve("file:///tmp/a%20b.m4a", in: folder).path == "/tmp/a b.m4a")
        #expect(AudioFiles.resolve("~/x.m4a", in: folder).path == NSHomeDirectory() + "/x.m4a")
    }

    /// A call recorded with each side on a channel: the second one has to be heard too.
    @Test func readsEveryChannelAndCutsInOrder() throws {
        let url = folder.appendingPathComponent("call.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000 * 70))
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][frame] = 0
            buffer.floatChannelData![1][frame] = 0.5 * sin(Float(frame) * 0.05)
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let samples = try Resampler.load(url)
        #expect(abs(Audio.seconds(samples) - 70) < 0.1)
        #expect(Audio.peakLevel(samples) > 0.1)

        let pieces = try AudioPieces(url)
        #expect(abs(pieces.seconds - 70) < 0.01)
        var joined: [Float] = []
        while let piece = try pieces.next() {
            #expect(abs(piece.start - Audio.seconds(joined)) < 0.001)
            #expect(Audio.seconds(piece.samples) <= 31)
            joined += piece.samples
        }
        #expect(joined == samples)
    }

    // MARK: Configuration files

    private let path = "/Users/ana/Applications/Musita.app/Contents/MacOS/musita-mcp"

    @Test func addsAndRemovesInTOML() throws {
        let before = "model = \"x\"\n\n[mcp_servers.other]\ncommand = \"other\"\n"
        let after = try AssistantConfig.adding(path, to: before, .toml)
        #expect(after.hasPrefix(before))
        #expect(AssistantConfig.command(in: after, .toml) == path)
        #expect(AssistantConfig.command(in: before, .toml) == nil)
        // Again, from another place: once in the file.
        let moved = try AssistantConfig.adding("/other", to: after, .toml)
        #expect(moved.components(separatedBy: "[mcp_servers.musita]").count == 2)
        #expect(AssistantConfig.command(in: moved, .toml) == "/other")
        // With what the assistant added below, and something after.
        let used = after + "\n[mcp_servers.musita.tools.list_meetings]\napproval_mode = \"approve\"\n\n[mcp_servers.musita-two]\ncommand = \"two\"\n"
        #expect(AssistantConfig.removing(from: used, .toml) == before + "\n[mcp_servers.musita-two]\ncommand = \"two\"\n")
        #expect(throws: (any Error).self) { try AssistantConfig.adding(path, to: "mcp_servers = {}\n", .toml) }
    }

    @Test func takesOverTheServerOfTheFormerName() throws {
        let old = "/Users/ana/Applications/Susurro.app/Contents/MacOS/susurro-mcp"
        let toml = "model = \"x\"\n\n[mcp_servers.susurro]\ncommand = \"\(old)\"\ntool_timeout_sec = 120\n\n[mcp_servers.susurro.tools.list_meetings]\napproval_mode = \"approve\"\n\n[mcp_servers.susurro-two]\ncommand = \"two\"\n"
        let renamed = try #require(AssistantConfig.renamingFormer(in: toml, .toml, command: path))
        #expect(renamed == toml.replacingOccurrences(of: old, with: path)
            .replacingOccurrences(of: "servers.susurro]", with: "servers.musita]").replacingOccurrences(of: "servers.susurro.", with: "servers.musita."))
        #expect(AssistantConfig.renamingFormer(in: renamed, .toml, command: path) == nil)

        let json = #"{"n":1,"mcpServers":{"other":{"command":"x"},"susurro":{"command":"\#(old)","env":{"A":"b"}}}}"#
        let after = try #require(AssistantConfig.renamingFormer(in: json, .json, command: path))
        let servers = try #require((JSONSerialization.jsonObject(with: Data(after.utf8)) as? [String: Any])?["mcpServers"] as? NSDictionary)
        #expect(servers == ["other": ["command": "x"], "musita": ["command": path, "env": ["A": "b"]]] as NSDictionary)
        // Someone else's server with that name is left alone.
        #expect(AssistantConfig.renamingFormer(in: #"{"mcpServers":{"susurro":{"command":"/opt/susurro"}}}"#, .json, command: path) == nil)
        // Already connected under the new name: only the former one goes.
        let both = try AssistantConfig.adding(path, to: toml, .toml)
        let left = try #require(AssistantConfig.renamingFormer(in: both, .toml, command: "/unused"))
        #expect(AssistantConfig.command(in: left, .toml) == path && !left.contains("servers.susurro]"))
    }

    @Test func addsAndRemovesInJSON() throws {
        let before = #"{"preferences":{"a":true,"n":1.5},"mcpServers":{"other":{"command":"x"}}}"#
        let after = try AssistantConfig.adding(path, to: before, .json)
        #expect(AssistantConfig.command(in: after, .json) == path)
        let back = AssistantConfig.removing(from: after, .json)
        func value(_ text: String) throws -> NSDictionary { try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary) }
        try #expect(value(back) == value(before))
        #expect(AssistantConfig.command(in: try AssistantConfig.adding(path, to: "", .json), .json) == path)
        #expect(throws: (any Error).self) { try AssistantConfig.adding(path, to: "{ broken", .json) }
    }
}
