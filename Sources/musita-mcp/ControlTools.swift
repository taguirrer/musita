import DictationCore
import Engines
import Foundation

/// What the assistant can change, if the user lets it: Settings › Privacy. The open app does it:
/// see `AssistantChannel`.
extension Tools {
    var control: [MCPTool] { [changeSetting, setAppStyle, editDictionary, editSnippets, ignoreLearnedWord, deleteFromHistory, controlMusita] }

    private static let asks = "Musita may ask the user on the screen first and wait up to 45 seconds for the answer."

    func ask(_ request: AssistantRequest) throws -> String {
        // What it is doing is told to whoever may read or control.
        guard AppSettings.assistantsControl || (request == .state && AppSettings.assistantsReadMore) else {
            if request == .state { try checkAllowed() }
            throw EngineError("The user hasn't let assistants change anything in Musita. They can in Musita: Settings › Privacy › \"\(tr("Controlar Musita", "Control Musita"))\". It counts at once; don't try to change it another way.")
        }
        do {
            let reply = try AssistantChannel.ask(request, at: EngineLocator.assistantsSocket)
            guard reply.isDone else { throw EngineError(reply.text) }
            return reply.text
        } catch AssistantChannel.Failure.notOpen {
            throw EngineError("Musita isn't open, and only the open app can do this. Ask the user to open it (if it is open, to update it), then try again.")
        } catch AssistantChannel.Failure.noReply {
            throw EngineError("Musita didn't answer, so it may or may not have been done. Check before trying again.")
        }
    }

    private func text(_ value: Any?) -> String { value as? String ?? "" }

    private var changeSetting: MCPTool {
        let settings = AppSetting.changeable
        return MCPTool(name: "change_setting", title: "Change a setting",
                       description: "Changes one of Musita's settings, only when the user asks for it. \(Self.asks) What records, keeps more, deletes or downloads always asks.",
                       properties: [
                           "setting": ["type": "string", "enum": settings.map(\.key), "description": "Which one:\n" + settings.map { setting in
                               "- \(setting.key): \(setting.title)." + (setting.detail.isEmpty ? "" : " \(setting.detail)")
                           }.joined(separator: "\n")],
                           "value": ["type": "string", "description": "on or off for a switch; for the rest, one of its values, or \"\(AppSetting.standardValue)\" for the usual one."],
                       ], required: ["setting", "value"], changes: true) { arguments in
            // Some assistants write a switch as a boolean.
            let value = (arguments["value"] as? String) ?? (arguments["value"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() ? ($0.boolValue ? "on" : "off") : $0.stringValue }
            return try ask(.change(setting: text(arguments["setting"]), value: value ?? ""))
        }
    }

    private var setAppStyle: MCPTool {
        MCPTool(name: "set_app_style", title: "Set an app's style",
                description: "How dictations are written in one app, when it isn't as everywhere else. For the style of the rest, use change_setting.",
                properties: [
                    "app": ["type": "string", "description": "Its name, or its bundle identifier."],
                    "style": ["type": "string", "enum": Style.allCases.map(\.rawValue), "description": "Left out, it stays as it is."],
                    "drawn_out": ["type": "boolean", "description": "Whether held vowels are written drawn out (\"síííí\"). Left out, it stays as it is."],
                    "remove": ["type": "boolean", "description": "True to have the app written as the rest again."],
                ], required: ["app"], changes: true) { arguments in
            let app = text(arguments["app"])
            if arguments["remove"] as? Bool == true { return try ask(.unstyleApp(app: app)) }
            let style = arguments["style"] as? String, drawnOut = arguments["drawn_out"] as? Bool
            guard style != nil || drawnOut != nil else { throw EngineError("say which style, or drawn_out, or remove") }
            return try ask(.styleApp(app: app, style: style, drawnOut: drawnOut))
        }
    }

    private static let edit: [String: Any] = ["type": "string", "enum": ["add", "remove"]]

    private func adds(_ value: Any?) throws -> Bool {
        switch text(value) {
        case "add": return true
        case "remove": return false
        case let other: throw EngineError("unknown action '\(other)': use add or remove")
        }
    }

    private var editDictionary: MCPTool {
        MCPTool(name: "edit_dictionary", title: "Edit the dictionary",
                description: "Adds a word to the user's dictionary, or removes it. A name alone is preferred when it is heard; with misheard, those words are always written as the term. \(Self.asks)",
                properties: [
                    "action": Self.edit,
                    "term": ["type": "string", "description": "The word as it is to be written."],
                    "misheard": ["type": "string", "description": "What is written instead by mistake, separated by \";\". Nothing that is also an ordinary word."],
                    "note": ["type": "string", "description": "A note for the user."],
                ], required: ["action", "term"], changes: true) { arguments in
            let term = text(arguments["term"])
            return try ask(adds(arguments["action"]) ? .addWord(term: term, misheard: text(arguments["misheard"]), note: text(arguments["note"])) : .removeWord(term: term))
        }
    }

    private var editSnippets: MCPTool {
        MCPTool(name: "edit_snippets", title: "Edit the snippets",
                description: "Adds a snippet (words that, when dictated, write a longer text), changes what one writes, or removes it. \(Self.asks)",
                properties: [
                    "action": Self.edit,
                    "trigger": ["type": "string", "description": "What the user says."],
                    "expansion": ["type": "string", "description": "What is written instead. Needed to add."],
                ], required: ["action", "trigger"], changes: true) { arguments in
            let trigger = text(arguments["trigger"])
            return try ask(adds(arguments["action"]) ? .addSnippet(trigger: trigger, expansion: text(arguments["expansion"])) : .removeSnippet(trigger: trigger))
        }
    }

    private var ignoreLearnedWord: MCPTool {
        MCPTool(name: "ignore_learned_word", title: "Ignore a learned word",
                description: "Has Musita not learn one of the words noted from the user's corrections, as read_vocabulary lists them. \(Self.asks)",
                properties: [
                    "heard": ["type": "string", "description": "What was heard."],
                    "meant": ["type": "string", "description": "What the user meant."],
                ], required: ["heard", "meant"], changes: true) { arguments in
            try ask(.ignoreLearned(heard: text(arguments["heard"]), meant: text(arguments["meant"])))
        }
    }

    private var deleteFromHistory: MCPTool {
        MCPTool(name: "delete_from_history", title: "Delete from the history",
                description: "Deletes dictations or meetings for good, by the ids of list_dictations and list_meetings. \(Self.asks)",
                properties: ["ids": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": 200]],
                required: ["ids"], changes: true) { arguments in
            let written = arguments["ids"] as? [String] ?? [], ids = written.compactMap { UUID(uuidString: $0) }
            guard !ids.isEmpty, ids.count == written.count, ids.count <= 200 else { throw EngineError("ids has to be a list of up to 200 ids, as list_dictations and list_meetings give them") }
            return try ask(.delete(ids: ids))
        }
    }

    private var controlMusita: MCPTool {
        MCPTool(name: "control_musita", title: "Control Musita",
                description: "Starts or stops recording a meeting or a spoken chat with Claude, goes back from the model trained on the user's voice to the original, or opens Musita's window. To switch Musita on or off, use change_setting with enabled. \(Self.asks)",
                properties: ["action": ["type": "string", "enum": AssistantRequest.Action.allCases.map(\.rawValue)]],
                required: ["action"], changes: true) { arguments in
            guard let action = AssistantRequest.Action(rawValue: text(arguments["action"])) else {
                throw EngineError("unknown action: use one of \(AssistantRequest.Action.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return try ask(.perform(action))
        }
    }
}
