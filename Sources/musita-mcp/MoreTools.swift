import DictationCore
import Engines
import Foundation

/// What the assistant can read only if the user lets it: Settings › Privacy.
extension Tools {
    /// Dictations are private in a way a meeting isn't, so being connected isn't enough. The tools
    /// are offered all the same: this way the assistant can say how to allow them.
    func checkAllowed() throws {
        guard AppSettings.assistantsReadMore else {
            throw EngineError("The user hasn't let assistants read this. They can in Musita: Settings › Privacy › \"\(tr("Leer también mis dictados", "Read my dictations too"))\". It counts at once; don't look for the data elsewhere.")
        }
    }

    private static let since: [String: Any] = ["type": "string", "description": "First day, YYYY-MM-DD."]
    private static let until: [String: Any] = ["type": "string", "description": "Last day, included, YYYY-MM-DD."]
    private static let skip: [String: Any] = ["type": "integer", "description": "How many of the newest to leave out, to go on from an earlier answer.", "minimum": 0]
    private static let offset: [String: Any] = ["type": "integer", "description": "Where to start, as given by the previous part. 0 by default.", "minimum": 0]
    /// A dictation longer than this is shown in part.
    private static let shownWhole = 1000

    var listDictations: MCPTool {
        MCPTool(name: "list_dictations", title: "List dictations",
                description: "What the user dictated with Musita, newest first, with date, app, id and text. Meetings aren't here: use list_meetings.",
                properties: [
                    "query": ["type": "string", "description": "Only dictations that have all these words, in any order. Ignores case and accents."],
                    "app": ["type": "string", "description": "Only those dictated into the app with this in its name."],
                    "since": Self.since, "until": Self.until,
                    "limit": ["type": "integer", "description": "How many at most. 20 by default.", "minimum": 1, "maximum": 200],
                    "skip": Self.skip,
                ]) { arguments in
            try checkAllowed()
            let query = arguments["query"] as? String ?? "", app = arguments["app"] as? String ?? ""
            let found = try dictations.find(query, app: app, since: day(arguments["since"]), until: endOfDay(arguments["until"]))
            guard !found.isEmpty else {
                if try !dictations.all().isEmpty { return "No dictation matches." }
                return "There are no dictations in Musita's history." + (AppSettings.keepsHistory ? "" : " Musita is set not to save it (Settings › Privacy).")
            }
            let skipped = count(arguments["skip"], otherwise: 0, least: 0)
            let shown = fitting(found.dropFirst(skipped).prefix(count(arguments["limit"], otherwise: 20, most: 200)).map { item in
                let isWhole = item.text.count <= Self.shownWhole
                return "\(about(item))" + (isWhole ? "" : " · in part, whole with read_transcript") + " · id: \(item.id.uuidString)" + "\n"
                    + (isWhole ? item.text : HistoryLibrary.excerpt(of: item.text, around: query, length: Self.shownWhole))
            })
            return summary(of: shown.count, from: skipped, in: found.count, "dictation(s)") + "\n\n" + shown.joined(separator: "\n\n")
        }
    }

    var readVocabulary: MCPTool {
        MCPTool(name: "read_vocabulary", title: "Read the vocabulary",
                description: "The words Musita knows from the user: the dictionary (names, and what to write for a misheard word), the snippets (a phrase said that stands for a longer text) and the words learned from the user's corrections.",
                properties: ["offset": Self.offset]) { arguments in
            try checkAllowed()
            let entries = PersonalDictionary(contentsOf: AppSettings.dictionaries).entries.map { entry in
                "- " + (entry.variants.isEmpty ? "" : entry.variants.joined(separator: "; ") + " → ") + entry.term + (entry.note.isEmpty ? "" : " · \(entry.note)")
            }
            let snippets = Snippets.peek(EngineLocator.supportFolder.appendingPathComponent("Snippets.json")).map { "- \($0.trigger) → \($0.expansion)" }
            let learned = LearnedStore.peek(EngineLocator.supportFolder.appendingPathComponent("Learned.json")).map { pair in
                "- \(pair.heard) → \(pair.meant) · fixed \(pair.sightings) time(s), last on \(date(pair.lastSeen))"
                    + (pair.kind == .ignored ? " · the user said not to learn it" : pair.isLearned ? " · learned by the user's own model" : "")
            }
            func section(_ title: String, _ lines: [String]) -> String {
                "\(title) (\(lines.count))\n" + (lines.isEmpty ? "None." : lines.joined(separator: "\n"))
            }
            let whole = [section("Dictionary: a name to prefer, or what is misheard → what to write", entries),
                         section("Snippets: what is said → what is written", snippets),
                         section("Noted from the user's corrections: what was heard → what they meant", learned)].joined(separator: "\n\n")
            let page = TextPage(of: whole, from: count(arguments["offset"], otherwise: 0, least: 0))
            return page.text + (page.hasMore ? "\n\n[There is more: call read_vocabulary with offset \(page.end).]" : "")
        }
    }

    var readStatistics: MCPTool {
        MCPTool(name: "read_statistics", title: "Read the statistics",
                description: "How much the user dictates with Musita, into which apps, and how long they wait for the text with each engine. Counts what is in the history, not what was deleted from it.",
                properties: [:]) { _ in
            try checkAllowed()
            let said = try dictations.all(), met = try meetings.all()
            let all = HistoryStore.Stats(of: said + met), alone = HistoryStore.Stats(of: said)
            var lines = ["Dictations: \(said.count), \(alone.words) words, \(clock(alone.audioSeconds)) of audio, \(alone.wordsPerMinute) words a minute",
                         "Meetings: \(met.count), \(all.words - alone.words) words, \(clock(all.audioSeconds - alone.audioSeconds)) of audio",
                         "Words today: \(all.wordsToday)", "Days in a row: \(all.streak)"]
            if let first = (said + met).map(\.date).min() { lines.append("Since: \(date(first))") }
            lines.append("History kept: \(AppSettings.keepsHistory ? "yes, up to 1000 dictations" : "no")")
            let apps = Dictionary(grouping: said) { $0.app ?? "unknown" }.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
            if !apps.isEmpty {
                lines += ["", "Dictations by app"] + apps.prefix(15).map { "- \($0.key): \($0.value.count)" }
            }
            let waits = Dictionary(grouping: PerformanceLog.peek(EngineLocator.supportFolder.appendingPathComponent("Performance.json")), by: \.engine)
            if !waits.isEmpty {
                lines += ["", "Wait from letting go of the key to the text, last dictations with each engine"] + waits.sorted { $0.key < $1.key }.map { engine, samples in
                    let summary = LatencySummary(samples.suffix(LatencySummary.window))
                    return String(format: "- %@: %.2f s typical, %.2f s one in ten (%d dictations)", engine, summary.medianWait, summary.slowWait, summary.count)
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    var readSettings: MCPTool {
        MCPTool(name: "read_settings", title: "Read the settings",
                description: "How Musita is set up: every setting, what it is set to and what it means. Those marked \"only the user\" can't be changed with change_setting.",
                properties: [:]) { _ in
            try checkAllowed()
            return AppSetting.all.map { setting in
                let (value, isStandard) = setting.value(in: AppSettings.defaults)
                return "- \(setting.key) · \(setting.title): \(value)" + (isStandard ? " (not changed)" : "") + (setting.asks == .userOnly ? " (only the user)" : "") + (setting.detail.isEmpty ? "" : " · \(setting.detail)")
            }.joined(separator: "\n")
        }
    }

    var readState: MCPTool {
        MCPTool(name: "read_state", title: "Read the state",
                description: "What Musita is doing right now: whether it is recording, in a meeting or in a chat, which engine is loaded, how far its downloads and updates have got, and what stops it from working. Musita has to be open.",
                properties: [:]) { _ in try ask(.state) }
    }

    var readClipboard: MCPTool {
        MCPTool(name: "read_clipboard", title: "Read the clipboard history",
                description: "What the user copied in any app, newest first: text, images (their size and file) and files (their paths). Only when the user asks about something they copied. It can have passwords and other people's data: don't repeat those unless asked to.",
                properties: [
                    "query": ["type": "string", "description": "Only text or files with all these words, in any order. Ignores case and accents."],
                    "kind": ["type": "string", "enum": ["text", "image", "files"]],
                    "app": ["type": "string", "description": "Only what was copied in the app with this in its name."],
                    "since": Self.since, "until": Self.until,
                    "limit": ["type": "integer", "description": "How many at most. 10 by default.", "minimum": 1, "maximum": 100],
                    "skip": Self.skip,
                    "id": ["type": "string", "description": "To read one whole, by the id given here, instead of a list."],
                    "offset": Self.offset,
                ]) { arguments in
            guard AppSettings.assistantsReadClipboard else {
                throw EngineError("The user hasn't let assistants read the clipboard history. They can in Musita: Settings › Privacy › \"\(tr("Leer el portapapeles", "Read the clipboard history"))\". It counts at once; don't look for the data elsewhere.")
            }
            guard AppSettings.keepsHistory else { return "Musita is set not to save the history (Settings › Privacy), so what was copied can't be read from here." }
            let url = EngineLocator.supportFolder.appendingPathComponent("Clipboard.json")
            let all: [ClipItem]
            do { all = try ClipboardStore.peek(url, retention: AppSettings.retention) } catch { throw Problem.reading(url, error) }
            if let id = arguments["id"] as? String {
                guard let item = all.first(where: { $0.id.uuidString == id.uppercased() }) else { throw EngineError("nothing copied has the id '\(id)': use one of those read_clipboard lists") }
                guard item.kind != .image else { return about(item) }
                let page = TextPage(of: item.text, from: count(arguments["offset"], otherwise: 0, least: 0))
                return "\(about(item))\n\n\(page.text)" + (page.hasMore ? "\n\n[There is more: call read_clipboard with this id and offset \(page.end).]" : "")
            }
            guard !all.isEmpty else { return "The clipboard history is empty." }
            let wanted = arguments["kind"] as? String
            let kind = wanted.flatMap(ClipItem.Kind.init)
            guard wanted == nil || kind != nil else { throw EngineError("unknown kind '\(wanted ?? "")': use text, image or files") }
            let query = arguments["query"] as? String ?? "", app = arguments["app"] as? String ?? ""
            let since = try day(arguments["since"]), until = try endOfDay(arguments["until"])
            let found = all.filter { item in
                if let kind, item.kind != kind { return false }
                if let since, item.date < since { return false }
                if let until, item.date >= until { return false }
                return item.matches(query, app: app)
            }
            guard !found.isEmpty else { return "Nothing copied matches." }
            let skipped = count(arguments["skip"], otherwise: 0, least: 0)
            let shown = fitting(found.dropFirst(skipped).prefix(count(arguments["limit"], otherwise: 10, most: 100)).map { item in
                guard item.kind != .image else { return about(item) }
                let isWhole = item.text.count <= Self.shownWhole
                return about(item) + (isWhole ? "" : " · in part, whole with its id") + "\n"
                    + (isWhole ? item.text : HistoryLibrary.excerpt(of: item.text, around: query, length: Self.shownWhole))
            })
            return summary(of: shown.count, from: skipped, in: found.count, "thing(s) copied") + "\n\n" + shown.joined(separator: "\n\n")
        }
    }

    private func about(_ item: ClipItem) -> String {
        var line = "\(date(item.date)) · \(item.app ?? "unknown app") · \(item.kind.rawValue)"
        if let width = item.pixelWidth, let height = item.pixelHeight { line += " · \(width)×\(height)" }
        if let name = item.imageFile { line += " · \(EngineLocator.supportFolder.appendingPathComponent("Clipboard/\(name)").path)" }
        return line + " · id: \(item.id.uuidString)"
    }

    var readLog: MCPTool {
        MCPTool(name: "read_log", title: "Read the log",
                description: "What Musita noted as it worked, the newest lines, oldest first, in the Mac's own time: to find out what went wrong. It has times, lengths, app names and errors, never what was dictated.",
                properties: [
                    "log": ["type": "string", "enum": AppLog.allCases.map(\.rawValue), "description": "app (by default): what Musita does. engine: what the engine of Cohere Transcribe says, since it last loaded. update: what the last update printed. Those two have no times."],
                    "errors_only": ["type": "boolean", "description": "Only the lines marked as errors. Only for app."],
                    "query": ["type": "string", "description": "Only the lines with this text, such as 'paste:' or 'engine:'. Ignores case and accents."],
                    "since": Self.since, "until": Self.until,
                    "limit": ["type": "integer", "description": "How many lines at most. 100 by default.", "minimum": 1, "maximum": 1000],
                    "skip": Self.skip,
                ]) { arguments in
            try checkAllowed()
            let name = arguments["log"] as? String ?? AppLog.app.rawValue
            guard let log = AppLog(rawValue: name) else {
                throw EngineError("unknown log '\(name)': use one of \(AppLog.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let errorsOnly = arguments["errors_only"] as? Bool ?? false
            let query = arguments["query"] as? String ?? "", since = try day(arguments["since"]), until = try endOfDay(arguments["until"])
            guard log == .app || (!errorsOnly && since == nil && until == nil) else {
                throw EngineError("the lines of the \(name) log have no times and aren't marked as errors: leave out errors_only, since and until")
            }
            let all: [AppLog.Entry]
            do { all = try AppLog.entries(at: log.url) } catch { throw Problem.reading(log.url, error) }
            guard !all.isEmpty else { return "The \(name) log is empty." }
            let found = all.filter { entry in
                if errorsOnly, !entry.isError { return false }
                if let since, entry.date.map({ $0 < since }) ?? true { return false }
                if let until, entry.date.map({ $0 >= until }) ?? true { return false }
                return query.isEmpty || entry.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            guard !found.isEmpty else {
                return "No line matches."
                    + (errorsOnly ? " Older versions of Musita didn't mark errors: for lines from then, look with query instead (can't, couldn't, failed, no audio)." : "")
            }
            let skipped = count(arguments["skip"], otherwise: 0, least: 0)
            let shown = fitting(found.reversed().dropFirst(skipped).prefix(count(arguments["limit"], otherwise: 100, most: 1000)).map { entry in
                (entry.date.map { date($0, "yyyy-MM-dd HH:mm:ss") + " " } ?? "") + (entry.isError ? "ERROR " : "") + entry.text
            })
            return summary(of: shown.count, from: skipped, in: found.count, "line(s)") + "\n\n" + shown.reversed().joined(separator: "\n")
        }
    }

    // MARK: Answers

    /// As many of `items` as an answer can hold: at least one, cut if it is longer by itself.
    private func fitting(_ items: [String]) -> [String] {
        var room = TextPage.length
        var kept: [String] = []
        for item in items {
            guard item.count <= room else {
                if kept.isEmpty { kept.append(item.prefix(room) + "…") }
                break
            }
            room -= item.count
            kept.append(item)
        }
        return kept
    }

    private func summary(of shown: Int, from skipped: Int, in total: Int, _ what: String) -> String {
        guard shown > 0 else { return "\(total) \(what); none left after leaving out \(skipped)." }
        guard shown < total else { return "\(total) \(what)." }
        let next = skipped + shown
        return "\(total) \(what), \(skipped + 1) to \(next) counting from the newest shown." + (next < total ? " For older ones, skip \(next)." : "")
    }

    func about(_ dictation: Dictation) -> String {
        "\(date(dictation.date)) · \(dictation.app ?? "unknown app") · \(dictation.words) words"
    }
}
