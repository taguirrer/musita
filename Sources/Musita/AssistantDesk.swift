import AppKit
import DictationCore
import Engines

/// Does what an AI assistant asks for through `musita-mcp`, the way the window's own controls do
/// it, if the user lets assistants control Musita. What records, keeps more, deletes, downloads or
/// has other words typed than those said waits for a click on a notice at the top of the screen: an
/// assistant may be repeating what it read in somebody else's text. The rest is done at once and the pill
/// says so. It also tells what the app is doing. All on the main queue.
final class AssistantDesk {
    typealias Reply = (AssistantReply) -> Void

    private let model: AppModel
    private let openWindow: () -> Void
    /// Lower than the notices about calls, which can show at the same time, and wider: what is
    /// being agreed to has to be read whole.
    private let banner = CallBanner(top: 150, widestText: 480)
    private var listener: AssistantListener?
    /// Tells apart the question on screen from those before it.
    private var question = 0
    /// Takes back the question on screen, if any.
    private var withdraw: (() -> Void)?
    private var controller: DictationController { model.controller }

    init(model: AppModel, openWindow: @escaping () -> Void) {
        self.model = model
        self.openWindow = openWindow
        follow()
    }

    /// Listens only while the user allows something it is for. Called whenever a preference changes.
    func follow() {
        if !Settings.assistantsControl { withdraw?() }
        let listens = Settings.assistantsControl || Settings.assistantsReadMore
        guard listens != (listener != nil) else { return }
        guard listens else {
            listener = nil
            return
        }
        listener = AssistantListener(at: Settings.assistantsURL) { [weak self] request, reply in
            guard let self else { return reply(.refused("Musita is closing.")) }
            // Told to whoever may do either: to stop a meeting one has to know there is one.
            if request == .state, Settings.assistantsControl || Settings.assistantsReadMore { return reply(.done(self.state)) }
            guard Settings.assistantsControl else { return reply(.refused("The user doesn't let assistants control Musita.")) }
            self.answer(request, reply)
        }
        if listener == nil { Log.error("assistants: can't listen at \(Settings.assistantsURL.path)") }
    }

    private func answer(_ request: AssistantRequest, _ reply: @escaping Reply) {
        switch request {
        case let .change(key, value): change(key, value, reply)
        case let .styleApp(app, style, drawnOut): styleApp(app, style, drawnOut, reply)
        case let .unstyleApp(app): unstyleApp(app, reply)
        case let .addWord(term, misheard, note): addWord(PersonalDictionary.Entry(term: term, misheard: misheard, note: note), reply)
        case let .removeWord(term): removeWord(term, reply)
        case let .addSnippet(trigger, expansion): addSnippet(trigger, expansion, reply)
        case let .removeSnippet(trigger): removeSnippet(trigger, reply)
        case let .ignoreLearned(heard, meant): ignoreLearned(heard, meant, reply)
        case let .delete(ids): delete(ids, reply)
        case let .perform(action): perform(action, reply)
        case .state: reply(.done(state))
        }
    }

    // MARK: Asking the user

    /// Asks with a notice, and does it only on a yes. No answer is a no.
    private func ask(_ title: String, _ detail: String, _ action: String, _ reply: @escaping Reply, then perform: @escaping () -> Void) {
        guard !banner.isShowing else {
            return reply(.refused("Musita is waiting for the user to answer another question. Try again once they have."))
        }
        question += 1
        let asked = question
        func end(_ body: () -> Void) {
            guard asked == question else { return }
            question += 1
            withdraw = nil
            banner.hide()
            body()
        }
        withdraw = { end { reply(.refused("The user no longer lets assistants control Musita, so nothing changed.")) } }
        banner.show(title, detail, app: Bundle.main.bundlePath, action: action, countdown: AssistantChannel.userPatience, refusal: "No",
                    dismiss: {
                        end {
                            Log.write("assistants: the user said no")
                            reply(.refused("The user said no. Don't ask again unless they tell you to."))
                        }
                    }, perform: { end(perform) })
        DispatchQueue.main.asyncAfter(deadline: .now() + AssistantChannel.userPatience) {
            end { reply(.refused("The user didn't answer Musita's question, so nothing changed. Tell them it shows at the top of the screen, and try again when they are ready.")) }
        }
    }

    private static var byAssistant: String { tr("Lo pide tu IA", "Your AI asks for it") }
    private static var forGood: String { tr("Lo pide tu IA · no se puede deshacer", "Your AI asks for it · can't be undone") }

    /// - Parameter shown: what the pill tells the user, when no question did.
    private func done(_ text: String, shown: String? = nil, _ reply: Reply) {
        if let shown { controller.notify(shown) }
        reply(.done(text))
    }

    /// Short enough for a line of the notice, on one line.
    private static func short(_ text: String, _ length: Int = 28) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > length ? line.prefix(length) + "…" : line
    }

    // MARK: What it is doing

    /// Not what is being said: only that something is.
    private var state: String {
        var lines = ["Musita \(Updater.version) is \(controller.isEnabled ? "on" : "switched off")."]
        lines.append("Now: \(activity)")
        switch controller.status {
        case _ where !controller.isEnabled: lines.append("Engine: none loaded while Musita is switched off")
        case .loading: lines.append("Engine: loading")
        case .noModel: lines.append("Engine: none, its model isn't on this Mac and hasn't been asked for")
        case .downloading: lines.append("Engine: waiting for its model to be downloaded")
        case let .ready(engine): lines.append("Engine: \(engine), ready")
        case let .failed(why): lines.append("Engine: failed: \(why)")
        }
        for job in controller.downloads.jobs.values.sorted(by: { $0.model.title < $1.model.title }) {
            let phase: String
            switch job.phase {
            case .checking: phase = "checking that it arrived intact"
            case .waiting: phase = "waiting for a connection, at \(Int(job.fraction * 100))%"
            case .downloading: phase = "\(Int(job.fraction * 100))%"
            }
            lines.append("Downloading \(job.model.title): \(phase) of \(ByteCountFormatter.string(fromByteCount: job.total, countStyle: .file))")
        }
        if let training { lines.append("Learning the user's voice: \(training)") }
        switch model.updater.phase {
        case .idle: break
        case .checking: lines.append("Update: looking for one")
        case .building: lines.append("Update: getting one ready")
        case .waiting: lines.append("Update: ready, waiting for Musita to be free")
        case .installing: lines.append("Update: installing, Musita is about to restart")
        }
        switch model.microphone {
        case .granted: break
        case .denied: lines.append("Problem: macOS doesn't let Musita use the microphone (System Settings › Privacy & Security › Microphone)")
        case .notAsked: lines.append("Problem: the user hasn't given Musita the microphone yet")
        }
        if controller.isEnabled, !controller.hotkeyActive { lines.append("Problem: macOS doesn't let the dictation key be used") }
        switch model.control {
        case .none: lines.append("Pasting: the user pastes each dictation, as Musita isn't allowed to")
        case .someApps: lines.append("Pasting: by itself in the apps the user chose")
        case .allApps: lines.append("Pasting: by itself in any app")
        }
        if banner.isShowing { lines.append("Waiting for the user to answer a question at the top of the screen") }
        return lines.joined(separator: "\n")
    }

    private var activity: String {
        if let start = controller.meetingStartedAt {
            return "recording a meeting for \(max(0, Int(Date().timeIntervalSince(start) / 60))) minute(s)"
        }
        if controller.isChatting { return "in a spoken chat with Claude" }
        if controller.isRecording { return "recording a dictation" }
        if controller.isTranscribing { return "turning a recording into text" }
        return controller.isBusy ? "busy with a dictation" : "nothing"
    }

    private var training: String? {
        switch model.training.phase {
        case .off: return nil
        case let .fetching(done): return "downloading what it needs, \(Int(done * 100))%"
        case let .failed(why): return "failed: \(why)"
        case let .training(done): return "training, \(Int(done * 100))%"
        case .examining: return "checking whether the new model does better"
        case let .waiting(wait):
            switch wait {
            case nil: return "on"
            case let .voice(minutes, needed)?: return "has \(minutes) of the \(needed) minutes of new voice it takes"
            case .power?: return "waiting for the Mac to be plugged in"
            case .lid?: return "waiting for the lid to be open"
            case .use?: return "waiting for the Mac to be left alone for 10 minutes"
            case .memory?: return "waiting for free memory"
            case .throttled?: return "waiting, the Mac is hot or saving power"
            }
        }
    }

    // MARK: Settings

    /// What isn't changed under a dictation, a meeting or a chat, which would be cut off.
    private static let disruptive: Set<String> = [SettingKey.enabled, SettingKey.hotkey, SettingKey.engine, SettingKey.whisperModel, SettingKey.language]

    private func change(_ key: String, _ written: String, _ reply: @escaping Reply) {
        guard let setting = AppSetting.changeable.first(where: { $0.key == key }) else {
            let isThere = AppSetting.all.contains { $0.key == key }
            return reply(.refused(isThere ? "'\(key)' can't be changed from here: only the user can, in Musita."
                : "There is no setting '\(key)'. These can be changed: \(AppSetting.changeable.map(\.key).joined(separator: ", "))."))
        }
        var value: String
        let missing: [DownloadableModel]
        do {
            value = try setting.parse(written)
            try check(key, &value)
            missing = models(for: key, value)
        } catch { return reply(.refused(error.localizedDescription)) }
        guard !(Self.disruptive.contains(key) && controller.isBusy) else {
            return reply(.refused("Musita is busy with a dictation, a meeting or a chat. Try again once it ends."))
        }
        let words = Self.words(value, of: setting)
        let apply = { [weak self] in
            guard let self else { return }
            // The user may have started one since the question came up.
            guard !(Self.disruptive.contains(key) && self.controller.isBusy) else {
                return reply(.refused("Musita is busy with a dictation, a meeting or a chat. Try again once it ends."))
            }
            self.apply(key, value)
            Log.write("assistants: changed \(key)")
            let result = missing.isEmpty ? "\(setting.title) is now \(setting.value(in: .standard).text)."
                : "Musita is downloading \(missing.map(\.title).joined(separator: " and ")); \(setting.title) changes by itself once it is here. read_state says how far it has got."
            self.done(result, shown: setting.asks(toSet: value) || !missing.isEmpty ? nil : words.told, reply)
        }
        // Set again to what it is, there is nothing to ask about.
        let current = setting.value(in: .standard)
        if missing.isEmpty, value.isEmpty ? current.isStandard : value == current.text { return reply(.done("\(setting.title) was already \(current.text).")) }
        guard setting.asks(toSet: value) || !missing.isEmpty else { return apply() }
        ask(words.question, consequence(of: key, value, missing), words.button, reply, then: apply)
    }

    /// What only the app can tell of a value; changes it to how it is stored.
    private func check(_ key: String, _ value: inout String) throws {
        guard !value.isEmpty else { return }
        switch key {
        case SettingKey.hotkey:
            guard let hotkey = Hotkey(rawValue: value), !Hotkey.refused.contains(hotkey.keyCode), !hotkey.isTakenFromApps else {
                throw EngineError("Only a modifier or a function key can be set from here, by its key code. The user can choose any other by pressing it in Musita: Settings › General.")
            }
            value = hotkey.rawValue
        case SettingKey.inputDevice:
            let inputs = AudioInputs.all(), wanted = value
            guard let input = inputs.first(where: { $0.uid == wanted }) ?? inputs.first(where: { $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame }) else {
                throw EngineError("There is no microphone '\(value)'. Connected now: \(inputs.map(\.name).joined(separator: ", ")). \"\(AppSetting.standardValue)\" is the one the Mac uses.")
            }
            value = input.uid
        case SettingKey.whisperModel:
            let known = EngineLocator.whisperModels().map(\.lastPathComponent) + ModelCatalog.mainWhisper.map(\.file)
            guard known.contains(value) else {
                throw EngineError("There is no Whisper model '\(value)': use one of \(Set(known).sorted().joined(separator: ", "))")
            }
        case SettingKey.style where value != Style.asIs.rawValue && !model.modelAvailable:
            throw EngineError("The styles that rewrite need Apple Intelligence, which isn't available on this Mac now.")
        case SettingKey.engine where value == EngineChoice.apple.rawValue && !AppleEngine.isAvailable:
            throw EngineError("Apple's engine needs a later macOS.")
        case SettingKey.ownVoice where value == "on" && !OwnVoiceReader.isInstalled:
            throw EngineError("There is no voice of the user's own to read with.")
        case SettingKey.trainAtNight where value == "on" && !NightTraining.isPossible:
            throw EngineError("This Mac can't train an engine: it takes an Apple chip and 16 GB of memory.")
        default: break
        }
    }

    /// The models that would have to be downloaded first.
    private func models(for key: String, _ value: String) -> [DownloadableModel] {
        let needed: [DownloadableModel]
        switch (key, value) {
        case (SettingKey.engine, _): return ModelCatalog.missing(for: EngineChoice(rawValue: value) ?? .automatic, language: Settings.language)
        case (SettingKey.whisperModel, _): needed = ModelCatalog.model(file: value).map { [$0] } ?? []
        case (SettingKey.livePreview, "on"): needed = EngineLocator.previewModel() == nil ? [ModelCatalog.preview] : []
        case (SettingKey.tellSpeakers, "on"): needed = [ModelCatalog.speakers]
        case (SettingKey.checkNames, "on"): needed = EngineLocator.namesModel() == nil ? [ModelCatalog.turbo, ModelCatalog.vad] : []
        default: needed = []
        }
        return needed.filter { !ModelCatalog.isInstalled($0) }
    }

    private static func words(_ value: String, of setting: AppSetting) -> (question: String, button: String, told: String) {
        let name = setting.name
        switch value {
        case "on" where setting.isToggle:
            return (tr("¿Activar «\(name)»?", "Turn on “\(name)”?"), tr("Activar", "Turn On"), tr("Tu IA ha activado «\(name)»", "Your AI turned on “\(name)”"))
        case "off" where setting.isToggle:
            return (tr("¿Desactivar «\(name)»?", "Turn off “\(name)”?"), tr("Desactivar", "Turn Off"), tr("Tu IA ha desactivado «\(name)»", "Your AI turned off “\(name)”"))
        default:
            let shown = shown(value, of: setting)
            return (tr("¿Cambiar «\(name)» a «\(shown)»?", "Change “\(name)” to “\(shown)”?"), tr("Cambiar", "Change"),
                    tr("Tu IA ha cambiado «\(name)» a «\(shown)»", "Your AI changed “\(name)” to “\(shown)”"))
        }
    }

    private static func shown(_ value: String, of setting: AppSetting) -> String {
        switch (setting.key, value) {
        case (_, ""): return tr("el habitual", "the usual one")
        case (SettingKey.history, "off"): return tr("no guardar", "don't keep")
        case (_, "off"): return tr("nada", "nothing")
        case (SettingKey.history, "forever"): return tr("siempre", "always")
        case (SettingKey.history, "month"): return tr("30 días", "30 days")
        case (SettingKey.history, "day"): return tr("24 horas", "24 hours")
        case (SettingKey.callAudio, "call"): return tr("la app de la llamada", "the call's app")
        case (SettingKey.callAudio, "everything"): return tr("todo lo que suene", "whatever plays")
        case (SettingKey.hotkey, _): return Hotkey(rawValue: value)?.keyCap ?? value
        case (SettingKey.inputDevice, _): return short(AudioInputs.all().first { $0.uid == value }?.name ?? value)
        case (SettingKey.style, _): return Style(rawValue: value)?.title ?? value
        default: return value
        }
    }

    /// The line under the question.
    private func consequence(of key: String, _ value: String, _ missing: [DownloadableModel]) -> String {
        if !missing.isEmpty {
            let size = ByteCountFormatter.string(fromByteCount: missing.reduce(0) { $0 + $1.bytes }, countStyle: .file)
            return tr("Lo pide tu IA · descarga \(size)", "Your AI asks for it · downloads \(size)")
        }
        switch (key, value) {
        case (SettingKey.history, _):
            guard let retention = HistoryStore.Retention(rawValue: value.isEmpty ? HistoryStore.Retention.forever.rawValue : value) else { break }
            let (dictations, copies) = model.losses(changingTo: retention)
            guard dictations + copies > 0 else { break }
            return tr("Lo pide tu IA · borra \(dictations) dictados y \(copies) copias", "Your AI asks for it · deletes \(dictations) dictations, \(copies) copies")
        case (SettingKey.keepVoice, "off"):
            return tr("Lo pide tu IA · borra \(model.voice.count) grabaciones", "Your AI asks for it · deletes \(model.voice.count) recordings")
        case (SettingKey.keepVoice, "on"): return tr("Lo pide tu IA · guarda el audio, cifrado", "Your AI asks for it · keeps the audio, encrypted")
        case (SettingKey.trainAtNight, "on"):
            return tr("Lo pide tu IA · guarda tu voz y descarga hasta 3,4 GB", "Your AI asks for it · keeps your voice, downloads up to 3.4 GB")
        default: break
        }
        return Self.byAssistant
    }

    /// As the Settings window does it. Its own controls follow by themselves.
    private func apply(_ key: String, _ value: String) {
        let defaults = UserDefaults.standard, on = value == "on"
        switch key {
        case SettingKey.enabled: return model.setEnabled(on)
        case SettingKey.engine: return model.choose(engine: EngineChoice(rawValue: value) ?? .automatic)
        case SettingKey.whisperModel: return model.choose(whisperModel: value)
        case SettingKey.livePreview: return model.setLivePreview(on)
        case SettingKey.tellSpeakers: return model.setTellSpeakers(on)
        case SettingKey.checkNames: return model.setCheckNames(on)
        case SettingKey.trainAtNight: return model.setTraining(on)
        default: break
        }
        if value.isEmpty {
            defaults.removeObject(forKey: key)
        } else if AppSetting.all.first(where: { $0.key == key })?.isToggle == true {
            defaults.set(on, forKey: key)
        } else {
            defaults.set(value, forKey: key)
        }
        switch key {
        case SettingKey.keepVoice: controller.voiceSettingChanged()
        case SettingKey.autoUpdate: model.updater.autoUpdateChanged()
        case SettingKey.inputDevice: model.chosenInputChanged()
        default: controller.settingsChanged()
        }
        model.refresh()
    }

    // MARK: Style by app

    private func styleApp(_ name: String, _ style: String?, _ drawnOut: Bool?, _ reply: @escaping Reply) {
        var rules = AppRules(json: UserDefaults.standard.string(forKey: SettingKey.appRules) ?? "")
        guard let app = Self.app(name, among: rules) else {
            return reply(.refused("There is no app '\(name)' on this Mac. Use the name it has in Applications, or its bundle identifier."))
        }
        // Without a rule yet, it starts as everywhere else.
        var writing = Settings.writing(in: app.id)
        if let style {
            guard let chosen = Style.allCases.first(where: { $0.rawValue.lowercased() == style.lowercased() }) else {
                return reply(.refused("Unknown style '\(style)': use one of \(Style.allCases.map(\.rawValue).joined(separator: ", "))"))
            }
            guard chosen == .asIs || model.modelAvailable else {
                return reply(.refused("The styles that rewrite need Apple Intelligence, which isn't available on this Mac now."))
            }
            writing.style = chosen
        }
        if let drawnOut { writing.drawnOut = drawnOut }
        rules.set(AppRule(id: app.id, name: app.name, writing: writing))
        save(rules)
        done("In \(app.name), Musita now writes with the style \(writing.style.rawValue), \(writing.drawnOut ? "with" : "without") drawn-out vowels.",
             shown: tr("Tu IA ha cambiado el estilo en \(Self.short(app.name)): \(writing.style.title)", "Your AI changed the style in \(Self.short(app.name)): \(writing.style.title)"), reply)
    }

    private func unstyleApp(_ name: String, _ reply: @escaping Reply) {
        var rules = AppRules(json: UserDefaults.standard.string(forKey: SettingKey.appRules) ?? "")
        guard let app = Self.app(name, among: rules), rules.rules.contains(where: { $0.id == app.id }) else {
            return reply(.refused("'\(name)' has no style of its own."))
        }
        rules.remove(app.id)
        save(rules)
        done("\(app.name) is now written as the rest.",
             shown: tr("Tu IA ha quitado el estilo propio de \(Self.short(app.name))", "Your AI removed the style of \(Self.short(app.name))"), reply)
    }

    private func save(_ rules: AppRules) {
        UserDefaults.standard.set(rules.json, forKey: SettingKey.appRules)
        Log.write("assistants: changed \(SettingKey.appRules)")
        model.refresh()
    }

    /// The app an assistant means: by identifier or by name, of those with a rule, open or installed.
    private static func app(_ asked: String, among rules: AppRules) -> (id: String, name: String)? {
        // WhatsApp's name starts with an invisible mark.
        func plain(_ name: String) -> String {
            String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
                .replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces).lowercased()
        }
        let wanted = plain(asked)
        guard !wanted.isEmpty else { return nil }
        if let rule = rules.rules.first(where: { $0.id.lowercased() == wanted || plain($0.name) == wanted }) { return (rule.id, rule.name) }
        let open = NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && ($0.bundleIdentifier?.lowercased() == wanted || plain($0.localizedName ?? "") == wanted)
        }
        if let open, let id = open.bundleIdentifier { return (id, open.localizedName ?? asked) }
        var url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: asked.trimmingCharacters(in: .whitespaces))
        if url == nil {
            let folders = ["/Applications", "/System/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
            url = folders.lazy.flatMap { folder in
                ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: folder).appendingPathComponent($0) }
            }.first { plain($0.lastPathComponent) == wanted || plain(FileManager.default.displayName(atPath: $0.path)) == wanted }
        }
        guard let url, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        return (id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }

    // MARK: Words

    private func addWord(_ entry: PersonalDictionary.Entry, _ reply: @escaping Reply) {
        // Read back from its line in the file, or it wouldn't be what was asked for.
        guard let saved = PersonalDictionary(markdown: PersonalDictionary(entries: [entry]).markdown).entries.last,
              PersonalDictionary(entries: [saved]).markdown == PersonalDictionary(entries: [entry]).markdown,
              saved.term == entry.term.trimmingCharacters(in: .whitespaces), saved.variants == entry.variants,
              ![entry.term, entry.misheard, entry.note].contains(where: { $0.contains(where: \.isNewline) }) else {
            return reply(.refused("A dictionary entry needs a term, on one line and without \"→\" or \" · \"."))
        }
        model.loadLists()
        if model.entries.contains(where: { $0.term == saved.term && Set($0.variants).isSuperset(of: saved.variants) }) {
            return reply(.done("'\(saved.term)' was already in the dictionary."))
        }
        let add = { [weak self] in
            guard let self else { return }
            guard self.model.add(saved) else { return reply(.refused("The dictionary couldn't be saved.")) }
            Log.write("assistants: added a word to the dictionary")
            self.done("'\(saved.term)' is in the dictionary.",
                      shown: saved.variants.isEmpty ? tr("Tu IA ha añadido «\(Self.short(saved.term))» al diccionario", "Your AI added “\(Self.short(saved.term))” to the dictionary") : nil, reply)
        }
        // A name is only preferred. A correction changes what the user dictates from now on.
        guard !saved.variants.isEmpty else { return add() }
        ask(tr("¿Escribir «\(Self.short(saved.term, 20))» en vez de lo que se oye?", "Write “\(Self.short(saved.term, 20))” instead of what is heard?"),
            tr("Lo pide tu IA · en vez de «\(Self.short(saved.variants.joined(separator: ", "), 36))»", "Your AI asks for it · instead of “\(Self.short(saved.variants.joined(separator: ", "), 36))”"),
            tr("Añadir", "Add"), reply, then: add)
    }

    private func removeWord(_ term: String, _ reply: @escaping Reply) {
        model.loadLists()
        let found = model.entries.filter { $0.term.localizedCaseInsensitiveCompare(term.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        guard let first = found.first else { return reply(.refused("'\(term)' isn't in Musita's own dictionary.")) }
        ask(tr("¿Quitar «\(Self.short(first.term))» del diccionario?", "Remove “\(Self.short(first.term))” from the dictionary?"), Self.forGood, tr("Quitar", "Remove"), reply) { [weak self] in
            guard let self else { return }
            found.forEach { self.model.removeEntry($0.id) }
            Log.write("assistants: removed a word from the dictionary")
            self.done("'\(first.term)' is no longer in the dictionary.", reply)
        }
    }

    private func addSnippet(_ trigger: String, _ expansion: String, _ reply: @escaping Reply) {
        let trigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trigger.isEmpty, !expansion.isEmpty, !trigger.contains(where: \.isNewline), trigger.count <= 80, expansion.count <= 5000 else {
            return reply(.refused("A snippet needs what is said, up to 80 characters on one line, and the text to write, up to 5000."))
        }
        // Always asked: it is typed wherever the user dictates those words, a terminal included.
        ask(tr("¿Añadir el fragmento «\(Self.short(trigger, 22))»?", "Add the snippet “\(Self.short(trigger, 22))”?"),
            tr("Tu IA · \(expansion.count) caracteres: \(Self.short(expansion, 32))", "Your AI · \(expansion.count) characters: \(Self.short(expansion, 32))"),
            tr("Añadir", "Add"), reply) { [weak self] in
            guard let self else { return }
            guard self.model.setSnippet(trigger, expansion) else { return reply(.refused("The snippets couldn't be saved.")) }
            Log.write("assistants: added a snippet")
            self.done("Saying '\(trigger)' now writes that text.", reply)
        }
    }

    private func removeSnippet(_ trigger: String, _ reply: @escaping Reply) {
        model.loadLists()
        let found = model.snippets.filter { $0.trigger.localizedCaseInsensitiveCompare(trigger.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }
        guard let first = found.first else { return reply(.refused("There is no snippet '\(trigger)'.")) }
        ask(tr("¿Quitar el fragmento «\(Self.short(first.trigger))»?", "Remove the snippet “\(Self.short(first.trigger))”?"), Self.forGood, tr("Quitar", "Remove"), reply) { [weak self] in
            guard let self else { return }
            found.forEach { self.model.removeSnippet($0.id) }
            Log.write("assistants: removed a snippet")
            self.done("The snippet '\(first.trigger)' is gone.", reply)
        }
    }

    private func ignoreLearned(_ heard: String, _ meant: String, _ reply: @escaping Reply) {
        guard let pair = controller.learned.pairs.first(where: {
            $0.kind != .ignored && $0.heard.localizedCaseInsensitiveCompare(heard) == .orderedSame && $0.meant.localizedCaseInsensitiveCompare(meant) == .orderedSame
        }) else { return reply(.refused("Musita hasn't noted '\(heard)' → '\(meant)'.")) }
        ask(tr("¿No aprender «\(Self.short(pair.heard, 14))» → «\(Self.short(pair.meant, 14))»?", "Don't learn “\(Self.short(pair.heard, 14))” → “\(Self.short(pair.meant, 14))”?"),
            Self.forGood, tr("No aprender", "Don't learn"), reply) { [weak self] in
            self?.model.ignore(pair)
            Log.write("assistants: ignored a learned word")
            self?.done("Musita won't learn '\(pair.heard)' → '\(pair.meant)'.", reply)
        }
    }

    // MARK: History

    private func delete(_ ids: [UUID], _ reply: @escaping Reply) {
        let ids = Set(ids)
        let found = controller.history.items.filter { ids.contains($0.id) }
        guard !found.isEmpty else { return reply(.refused("None of those is in the history.")) }
        let meetings = found.filter { $0.isMeeting == true }.count, dictations = found.count - meetings
        let what = [dictations == 0 ? nil : dictations == 1 ? tr("1 dictado", "1 dictation") : tr("\(dictations) dictados", "\(dictations) dictations"),
                    meetings == 0 ? nil : meetings == 1 ? tr("1 reunión", "1 meeting") : tr("\(meetings) reuniones", "\(meetings) meetings")].compactMap { $0 }.joined(separator: tr(" y ", " and "))
        ask(tr("¿Borrar \(what)?", "Delete \(what)?"), Self.forGood, tr("Borrar", "Delete"), reply) { [weak self] in
            guard let self else { return }
            found.forEach { self.model.remove($0) }
            Log.write("assistants: deleted \(found.count) from the history")
            self.done("Deleted \(found.count)" + (found.count < ids.count ? "; \(ids.count - found.count) weren't in the history." : "."), reply)
        }
    }

    // MARK: Actions

    private func perform(_ action: AssistantRequest.Action, _ reply: @escaping Reply) {
        Log.write("assistants: asked for \(action.rawValue)")
        switch action {
        case .startMeeting:
            guard !controller.isInMeeting else { return reply(.done("A meeting was already being recorded.")) }
            guard canRecord(reply) else { return }
            ask(tr("¿Grabar una reunión?", "Record a meeting?"), Self.byAssistant, tr("Grabar", "Record"), reply) { [weak self] in
                guard let self else { return }
                // It may have started by itself, or something else, while the question was up.
                if !self.controller.isInMeeting { self.model.toggleMeeting() }
                reply(self.controller.isInMeeting ? .done("Musita is recording the meeting. Its transcript will be in list_meetings once it is stopped.")
                    : .refused("The meeting didn't start; Musita says why on the screen."))
            }
        case .stopMeeting:
            guard controller.isInMeeting else { return reply(.refused("No meeting is being recorded.")) }
            model.toggleMeeting()
            done("The meeting ended. Its transcript will be in list_meetings in a moment.", shown: tr("Tu IA ha terminado la reunión", "Your AI ended the meeting"), reply)
        case .startChat:
            guard !controller.isChatting else { return reply(.done("A chat was already on.")) }
            guard model.canChat else { return reply(.refused("Chat mode needs the Claude app.")) }
            guard canRecord(reply) else { return }
            ask(tr("¿Empezar una charla con Claude?", "Start a chat with Claude?"), Self.byAssistant, tr("Empezar", "Start"), reply) { [weak self] in
                guard let self else { return }
                if !self.controller.isChatting { self.model.toggleChat() }
                reply(self.controller.isChatting ? .done("Chat mode is on.") : .refused("The chat didn't start; Musita says why on the screen."))
            }
        case .stopChat:
            guard controller.isChatting else { return reply(.refused("No chat is on.")) }
            model.toggleChat()
            done("The chat ended.", shown: tr("Tu IA ha terminado la charla", "Your AI ended the chat"), reply)
        case .useOriginalModel:
            guard model.training.hasLearned else { return reply(.refused("Musita is already using the original model.")) }
            ask(tr("¿Volver al modelo original?", "Go back to the original model?"),
                tr("Lo pide tu IA · borra lo aprendido de tu voz", "Your AI asks for it · deletes what it learned"), tr("Volver", "Go back"), reply) { [weak self] in
                self?.model.training.goBack()
                self?.done("Musita is back to the original model.", reply)
            }
        case .openWindow:
            openWindow()
            reply(.done("Musita's window is open."))
        }
    }

    /// Says why not, when it can't.
    private func canRecord(_ reply: Reply) -> Bool {
        if !controller.isEnabled {
            reply(.refused("Musita is switched off."))
        } else if controller.isBusy {
            reply(.refused("Musita is busy with a dictation, a meeting or a chat. Try again once it ends."))
        } else {
            return true
        }
        return false
    }
}
