import AppKit
import Carbon.HIToolbox
import DictationCore
import Engines
import SwiftUI
import UniformTypeIdentifiers

/// The settings, in four short tabs of cards. Each row says what it is and, in a line of small
/// print, what it does; the control sits at the right, drawn to match rather than the stock
/// pop-up button.
struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general, voice, style, learning, privacy

        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: return tr("General", "General")
            case .voice: return tr("Voz", "Voice")
            case .style: return tr("Estilo", "Style")
            case .learning: return tr("Aprendizaje", "Learning")
            case .privacy: return tr("Privacidad", "Privacy")
            }
        }
    }

    @ObservedObject var model: AppModel
    @ObservedObject private var updater: Updater
    @AppStorage(Settings.Key.hotkey) private var hotkey = Hotkey.rightCommand.rawValue
    @AppStorage(Settings.Key.language) private var language = ""
    @AppStorage(UILanguage.key) private var uiLanguage = UILanguage.system.rawValue
    @AppStorage(Settings.Key.cleanUp) private var cleanUp = true
    @AppStorage(Settings.Key.takeBack) private var takeBack = true
    @AppStorage(Settings.Key.sounds) private var sounds = true
    @AppStorage(Settings.Key.lowerVolume) private var lowerVolume = false
    @AppStorage(Settings.Key.ownVoice) private var ownVoice = false
    @AppStorage(Settings.Key.engine) private var engine = EngineChoice.automatic.rawValue
    @AppStorage(Settings.Key.whisperModel) private var whisperModel = ""
    @AppStorage(Settings.Key.inputDevice) private var inputDevice = ""
    @AppStorage(Settings.Key.callAudio) private var callAudio = CallRecorder.Source.call.rawValue
    @AppStorage(Settings.Key.offerCalls) private var offerCalls = true
    @AppStorage(Settings.Key.chatReading) private var chatReading = ChatReading.gist.rawValue
    @AppStorage(Settings.Key.chatSending) private var chatSending = ChatSending.word.rawValue
    @AppStorage(Settings.Key.chatWaits) private var chatWaits = false
    @AppStorage(Settings.Key.history) private var retention = HistoryStore.Retention.forever.rawValue
    @AppStorage(Settings.Key.learn) private var learn = true
    @AppStorage(Settings.Key.matchNames) private var matchNames = false
    @AppStorage(Settings.Key.keepVoice) private var keepVoice = false
    @AppStorage(Settings.Key.trainAtNight) private var trainAtNight = false
    @AppStorage(Settings.Key.autoUpdate) private var autoUpdate = true
    @AppStorage(Settings.Key.updateBranch) private var updateBranch = UpdatePolicy.defaultBranch
    @AppStorage(Settings.Key.livePreview) private var livePreview = true
    @AppStorage(Settings.Key.tellSpeakers) private var tellSpeakers = false
    @AppStorage(Settings.Key.checkNames) private var checkNames = false
    @AppStorage(Settings.Key.clipboardHistory) private var clipboardHistory = true
    @AppStorage(Settings.Key.assistantsReadMore) private var assistantsReadMore = false
    @AppStorage(Settings.Key.assistantsReadClipboard) private var assistantsReadClipboard = false
    @AppStorage(Settings.Key.assistantsControl) private var assistantsControl = false
    @AppStorage(Settings.Key.style) private var style = Style.asIs.rawValue
    @AppStorage(Settings.Key.drawnOut) private var drawnOut = false
    @AppStorage(Settings.Key.appRules) private var appRules = ""
    @State private var tab: Tab
    @State private var confirmingClear = false
    @State private var confirmingVoice = false
    @State private var confirmingVoiceOff = false
    @State private var confirmingTraining = false
    @State private var confirmingOriginal = false
    /// A shorter retention that would delete something, until the user says yes.
    @State private var shorterRetention: HistoryStore.Retention?
    /// Read again whenever the app comes back to the front, as from Keyboard settings.
    @State private var globeHasAction = Hotkey.globeKeyHasAction
    /// Read when the settings open, in the background because it takes a moment, and again
    /// then too, as after downloading a better one.
    @State private var readingVoice: SpeechVoice?
    @State private var hasReadVoice = false
    private let hasOwnVoice = OwnVoiceReader.isInstalled
    /// The output in use, if its volume can't be lowered.
    @State private var fixedOutput: String?
    /// The assistants that can use Musita, read from their files.
    @State private var connected: Set<Assistant> = []
    /// Changed since the window opened: they notice when they are opened again.
    @State private var toReopen: Set<Assistant> = []
    @State private var assistantProblem: String?
    @State private var copiedCommand = false

    init(model: AppModel, tab: Tab = .general) {
        self.model = model
        _updater = ObservedObject(wrappedValue: model.updater)
        _tab = State(initialValue: tab)
    }

    @Environment(\.wide) private var wide

    var body: some View {
        Group {
            if wide {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(tr("Ajustes", "Settings")).font(.ui(.heading, .semibold))
                        tabs
                        VStack(spacing: 10) { cards }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 0) {
                    tabs.padding(.top, 8).padding(.bottom, 2)
                    ScrollView {
                        VStack(spacing: 8) { cards }.padding(.horizontal, 8).padding(.vertical, 6)
                    }
                }
            }
        }
        .toggleStyle(SmallSwitch())
        .confirmationDialog(tr("¿Borrar todo el historial, dictados y portapapeles?", "Delete the whole history, dictations and clipboard?"), isPresented: $confirmingClear) {
            Button(tr("Borrar todo", "Delete All"), role: .destructive) { model.clearHistory() }
        } message: {
            Text(tr("No se puede deshacer.", "This can't be undone."))
        }
        .confirmationDialog(tr("¿Borrar los dictados guardados para entrenar?", "Delete the dictations kept for training?"), isPresented: $confirmingVoice) {
            Button(tr("Borrar", "Delete"), role: .destructive) { model.deleteVoice() }
        } message: {
            Text(tr("Se borran el audio y la clave que lo cifra. No se puede deshacer.", "The audio and the key that encrypts it are deleted. This can't be undone."))
        }
        .confirmationDialog(tr("¿Dejar de guardar tu voz y borrar lo guardado?", "Stop keeping your voice and delete what was kept?"), isPresented: $confirmingVoiceOff) {
            Button(tr("Desactivar y borrar", "Turn Off and Delete"), role: .destructive) { keepVoice = false }
        } message: {
            Text(tr("Se borran \(voiceLine) y la clave que los cifra. No se puede deshacer.", "\(voiceLine) and the key that encrypts them are deleted. This can't be undone.")
                + (trainAtNight ? tr(" «Aprender mi voz» también se apaga; lo ya aprendido se queda.", " “Learn my voice” is turned off too; what it has learned stays.") : ""))
        }
        .confirmationDialog(tr("¿Aprender tu voz mientras no usas el Mac?", "Learn your voice while you're not using the Mac?"), isPresented: $confirmingTraining) {
            Button(tr("Descargar y activar", "Download and Turn On")) { model.setTraining(true) }
        } message: {
            Text(tr("Cuando haya media hora de dictados, entrena con ellos el motor con el que dictas, Cohere o Whisper turbo, si el Mac lleva 10 minutos quieto, enchufado y con la tapa abierta. Solo cambia de modelo si acierta más contigo, y entonces borra el audio que usó. Todo ocurre en este Mac. Descarga herramientas y frases de ejemplo que ocupan cerca de 1 GB, y el modelo entrenado, hasta otros 2,4 GB. Mientras tanto guarda tus dictados, cifrados.",
                    "Once there is half an hour of dictations, it trains the engine you dictate with, Cohere or Whisper turbo, on them if the Mac has been left alone for 10 minutes, plugged in and with the lid open. It changes to the new model only if it gets you right more often, and then deletes the audio it used. It all happens on this Mac. It downloads tools and sample sentences that take about 1 GB, and the trained model up to another 2.4 GB. Meanwhile it keeps your dictations, encrypted."))
        }
        .confirmationDialog(tr("¿Volver al modelo original?", "Go back to the original model?"), isPresented: $confirmingOriginal) {
            Button(tr("Volver al original", "Go Back"), role: .destructive) { model.training.goBack() }
        } message: {
            Text(tr("Se borra lo aprendido de tu voz. No se puede deshacer, porque el audio del que aprendió ya no está.", "What was learned of your voice is deleted. This can't be undone, as the audio it learned from is gone."))
        }
        .confirmationDialog(tr("¿Guardar el historial menos tiempo?", "Keep the history for less time?"),
                            isPresented: Binding(get: { shorterRetention != nil }, set: { if !$0 { shorterRetention = nil } }),
                            presenting: shorterRetention) { shorter in
            Button(tr("Cambiar y borrar", "Change and Delete"), role: .destructive) { retention = shorter.rawValue }
        } message: { shorter in
            Text(lossLine(shorter))
        }
        .onChange(of: keepVoice) { model.controller.voiceSettingChanged() }
        .onChange(of: hotkey) { model.controller.settingsChanged() }
        .onChange(of: uiLanguage) { model.controller.settingsChanged() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            globeHasAction = Hotkey.globeKeyHasAction
            readVoice()
            connected = Set(Assistant.allCases.filter(\.isConnected))
        }
        .onChange(of: retention) {
            model.controller.settingsChanged()
            model.refresh()
        }
        .onChange(of: learn) { model.refreshAdvice() }
        .onChange(of: matchNames) { model.refreshAdvice() }
        .onChange(of: language) {
            model.controller.settingsChanged()
            model.refreshAdvice()
        }
        .onChange(of: cleanUp) { model.controller.settingsChanged() }
        .onChange(of: takeBack) { model.controller.settingsChanged() }
        .onChange(of: offerCalls) { model.controller.settingsChanged() }
        .onChange(of: clipboardHistory) { model.controller.settingsChanged() }
        .onAppear {
            model.shownTab = tab
            readVoice()
            connected = Set(Assistant.allCases.filter(\.isConnected))
        }
        .onChange(of: tab) { model.shownTab = tab }
        .onReceive(model.$settingsRequest.compactMap { $0 }) { requested in
            tab = requested
            DispatchQueue.main.async { model.settingsRequest = nil }
        }
    }

    private var tabs: some View {
        Segmented(options: Tab.allCases.map { ($0, $0.title) }, selection: $tab, glass: true)
    }

    @ViewBuilder private var cards: some View {
        switch tab {
        case .general: general
        case .voice: voice
        case .style: writing
        case .learning: learning
        case .privacy: privacy
        }
    }

    private func readVoice() {
        DispatchQueue.global(qos: .userInitiated).async {
            let voice = Speaker.voice(for: nil)
            DispatchQueue.main.async {
                readingVoice = voice
                hasReadVoice = true
            }
        }
    }

    private var volumeLine: String {
        guard let fixedOutput else { return tr("Suene lo que suene · vuelve a subir al acabar", "Whatever is playing · back up when you stop") }
        return tr("La salida actual (\(fixedOutput)) no deja cambiar el volumen", "The current output (\(fixedOutput)) has no volume to change")
    }

    private var readingVoiceLine: String {
        guard hasReadVoice else { return tr("Con una voz de macOS", "With a macOS voice") }
        guard let readingVoice else { return tr("macOS no tiene ninguna voz instalada", "macOS has no voice installed") }
        return readingVoice.quality > 1 ? tr("Con \(readingVoice.name)", "With \(readingVoice.name)")
            : tr("Con \(readingVoice.name) · macOS tiene voces más naturales", "With \(readingVoice.name) · macOS has more natural voices")
    }

    // MARK: Tabs

    @ViewBuilder private var general: some View {
        Card {
            SettingRow("command", tr("Tecla de dictado", "Dictation key"), hotkeyDetail) {
                KeyRecorder(rawValue: $hotkey) { model.controller.pauseHotkey($0) }
            }
            if Hotkey(rawValue: hotkey)?.keyCode == Int64(kVK_Function), globeHasAction {
                SettingRow("exclamationmark.triangle", tr("La tecla 🌐 tiene su propia función", "🌐 key has its own job"), tr("Pon «Pulsar tecla 🌐 para» en «No hacer nada»", "Set “Press 🌐 key to” to Do Nothing")) {
                    Button(tr("Abrir", "Open")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    }
                    .buttonStyle(.action)
                }
                .help(tr("macOS abre el selector de emojis (o cambia la fuente de entrada, o dicta) al pulsar 🌐, y el doble toque para dictar sin manos lo abre y lo cierra. En Ajustes de Teclado, pon «Pulsar tecla 🌐 para» en «No hacer nada».", "macOS opens the emoji picker (or switches input source, or dictates) when 🌐 is pressed, and a double tap to dictate hands-free opens and closes it. In Keyboard settings, set “Press 🌐 key to” to Do Nothing."))
            }
            SettingRow("doc.on.clipboard", tr("Pegar por ti", "Paste for you"), pasteDetail) {
                if model.control == .allApps {
                    Image(systemName: "checkmark").font(.ui(.small, .semibold)).foregroundStyle(.green)
                        .accessibilityLabel(tr("Activado", "On"))
                } else {
                    Button(model.control == .none ? tr("Activar…", "Turn on…") : tr("Cambiar…", "Change…"), action: model.openPasteGuide)
                        .buttonStyle(.action)
                }
            }
            .help(tr("Necesita el permiso «\(ControlAccess.name)». Sin él, Musita deja el texto copiado, no aprende de lo que corriges y no puede elegir del portapapeles con las flechas.",
                     "Needs the “\(ControlAccess.name)” permission. Without it, Musita leaves the text copied, doesn't learn from what you fix and can't pick from the clipboard with the arrows."))
            SettingRow("textformat", tr("Idioma de la app", "App language"), tr("Menús, ajustes y avisos", "Menus, settings and notices")) {
                Segmented(options: [(UILanguage.es.rawValue, "Español"), (UILanguage.en.rawValue, "English")], selection: $uiLanguage)
            }
            SettingRow("globe", tr("Idioma del dictado", "Dictation language"), tr("De lo que dices", "Of what you say")) {
                ValueMenu(options: Settings.languages.map { ($0.code, $0.title) }, selection: $language)
            }
        }
        Card {
            SettingRow("wand.and.sparkles", tr("Limpiar", "Clean up"), tr("Quita muletillas, obedece «nueva línea»", "Drop fillers, obey “new line”")) { Toggle("", isOn: $cleanUp) }
            SettingRow("arrow.uturn.backward", tr("Entender correcciones", "Understand corrections"), tr("«El martes, no, el jueves» escribe «el jueves»", "“Tuesday, no, Thursday” writes “Thursday”")) { Toggle("", isOn: $takeBack) }
                .help(tr("Si te corriges con «no», «perdón», «digo» o «mejor» y repites la frase bien, se escribe solo lo último. Necesita una pequeña pausa al corregirte. En la duda no toca nada, y las reuniones se transcriben tal cual.",
                         "If you correct yourself with “no”, “sorry” or “I mean” and say the phrase again, only the last one is written. It needs a short pause as you correct yourself. When in doubt it leaves the text alone, and meetings are written down as they are said."))
            SettingRow("speaker.wave.2", tr("Sonidos", "Sounds"), tr("Al empezar y terminar de escuchar", "When listening starts and ends")) { Toggle("", isOn: $sounds) }
            SettingRow("speaker.wave.1", tr("Bajar un poco el volumen al dictar", "Lower the volume a little while dictating"), volumeLine,
                       dot: lowerVolume && fixedOutput != nil ? .orange : nil) { Toggle("", isOn: $lowerVolume) }
                .task { for await output in VolumeDucker.fixedOutputs() { fixedOutput = output } }
                .help(tr("Mientras hablas, el volumen del Mac baja un poco, sin que la música se corte, y al acabar vuelve a donde estaba: Spotify, Música, Tidal, un vídeo en el navegador… En la charla baja mientras hablas y mientras Musita te lee la respuesta. En las reuniones no cambia. Las salidas sin volumen propio, como algunas pantallas HDMI e interfaces de audio, se quedan igual.",
                         "While you speak, the Mac's volume fades down a little, without cutting the music, and when you stop, back to where it was: Spotify, Music, Tidal, a video in the browser… In a chat it goes down while you speak and while Musita reads you the answer. It doesn't change in meetings. Outputs with no volume of their own, such as some HDMI screens and audio interfaces, stay as they are."))
            SettingRow("text.bubble", tr("Leer en voz alta", "Read aloud"), readingVoiceLine) {
                Button(tr("Voces…", "Voices…"), action: Speaker.openVoiceSettings).buttonStyle(.action)
            }
            .help(tr("Musita lee con la mejor voz que tenga macOS para el idioma del texto. Para descargar otra: Ajustes del Sistema › Accesibilidad › Lectura y voz › Voz del sistema.",
                     "Musita reads with the best voice macOS has for the text's language. To download another: System Settings › Accessibility › Read & Speak › System voice."))
            if hasOwnVoice {
                SettingRow("person.wave.2", tr("Leer con tu voz cercana", "Read in your close voice"),
                           tr("En español · usa unos 3,5 GB de memoria mientras lee", "In Spanish · takes about 3.5 GB of memory while it reads")) { Toggle("", isOn: $ownVoice) }
                    .help(tr("La voz hecha a partir de la tuya, que suena a alguien cercano. Se hace en tu Mac. Los textos en otros idiomas, y cualquiera si esta voz falla, los lee la de macOS.",
                             "The voice made from yours, which sounds like someone close to you. It works on your Mac. Texts in other languages, and any text if this voice fails, are read by macOS's."))
            }
        }
        Card {
            SettingRow("power", tr("Abrir al iniciar sesión", "Open at login"), nil) {
                Toggle("", isOn: Binding(get: { model.loginItem }, set: model.setLoginItem))
            }
        }
        Card {
            if Updater.isAvailable {
                SettingRow("arrow.triangle.2.circlepath", tr("Actualizar automáticamente", "Update automatically"), updater.line, dot: updateDot) {
                    Toggle("", isOn: $autoUpdate)
                }
                .help(updateHelp)
                .onChange(of: autoUpdate) { updater.autoUpdateChanged() }
            }
            // A downloaded app has no folder to build from.
            if Updater.checkout != nil {
                SettingRow("arrow.triangle.branch", tr("Rama", "Branch"), tr("La que se sigue en origin", "The one followed on origin")) {
                    ValueMenu(options: branchOptions, selection: $updateBranch)
                }
                .help(tr("Si la carpeta está en un commit suelto (detached HEAD), pasa a la rama elegida. Si está en otra rama, no la cambia: cámbiala tú o elige esa.",
                         "If the folder is on a loose commit (detached HEAD), it moves to the chosen branch. If it's on another branch, it isn't switched: switch it yourself or pick that one."))
                .onChange(of: updateBranch) { updater.branchChanged() }
            }
            SettingRow("arrow.down.circle", tr("Versión \(Updater.version)", "Version \(Updater.version)"), nil) {
                if Updater.isAvailable {
                    Button(tr("Buscar actualizaciones ahora", "Check for updates now")) { updater.checkNow() }
                        .buttonStyle(.action)
                        .disabled(updater.phase != .idle)
                }
            }
            // The website it opens goes up with the first version that isn't a beta.
            if ReleaseUpdater.isAvailable, !Updater.isBeta {
                SettingRow("heart", tr("Apoyar Musita", "Support Musita"), tr("Es gratis y se mantiene con donaciones", "It's free, and kept going by donations")) {
                    Button(tr("Donar", "Donate")) { NSWorkspace.shared.open(Self.donations) }
                        .buttonStyle(.action)
                }
            }
        }
    }

    @ViewBuilder private var writing: some View {
        Card {
            SettingRow("text.quote", tr("Estilo", "Style"), tr("En las apps sin uno propio", "In apps without their own")) {
                ValueMenu(options: styleOptions, selection: $style)
            }
            .help(styleHelp)
            SettingRow("waveform", tr("Sonidos alargados", "Drawn-out sounds"), tr("«Sí» sostenido se escribe «siiiii»", "A held “no” is written “nooooo”")) {
                Toggle("", isOn: $drawnOut)
            }
            .help(drawnOutHelp)
        }
        Card {
            ForEach(AppRules(json: appRules).rules) { rule in
                AppRuleRow(rule: rule, styles: styleOptions, drawnOutHelp: drawnOutHelp) { changed in
                    edit { $0.set(changed) }
                } remove: {
                    edit { $0.remove(rule.id) }
                }
            }
            SettingRow("plus", tr("Añadir una app", "Add an app"), tr("Con su propio estilo", "With a style of its own")) {
                Menu(tr("Elegir", "Choose")) {
                    ForEach(openApps, id: \.id) { app in Button(app.name) { add(app.id, app.name) } }
                    Divider()
                    Button(tr("Otra…", "Other…")) { pickApp() }
                }
                .menuStyle(.button)
                .buttonStyle(.action)
                .menuIndicator(.hidden)
            }
            .help(tr("Vale la app que está delante al pegar. Una web cuenta como el navegador en el que está abierta.",
                     "What counts is the app in front when the text is pasted. A website counts as the browser it is open in."))
        }
        if !model.modelAvailable {
            Text(tr("Los estilos que reescriben necesitan Apple Intelligence. Los sonidos alargados, no.",
                    "The styles that rewrite need Apple Intelligence. Drawn-out sounds don't."))
                .font(.ui(.small)).foregroundStyle(Color.quiet)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
        }
    }

    /// Without the language model there is only "as spoken" to choose.
    private var styleOptions: [(String, String)] {
        Style.allCases.filter { model.modelAvailable || $0 == .asIs || $0.rawValue == style }.map { ($0.rawValue, $0.title) }
    }

    private var styleHelp: String {
        tr("Antes de pegar, el modelo de lenguaje de este Mac reescribe el dictado en ese estilo y la píldora lo enseña: ↩ pega la versión reescrita, esc el dictado tal cual. Nunca se pega sin que lo veas, porque a veces cambia el sentido. Casual y semi formal suelen salir bien; muy formal, peor.",
           "Before pasting, this Mac's language model rewrites the dictation in that style and the pill shows it: ↩ pastes the rewrite, esc the dictation as spoken. It is never pasted unseen, because it sometimes changes the meaning. Casual and semi-formal usually come out well; very formal, less so.")
    }

    private var drawnOutHelp: String {
        tr("Una vocal que sostienes casi un segundo o más se escribe repetida, más veces cuanto más dura. Las que alargas menos, como al pensar qué decir, se dejan igual.",
           "A vowel you hold for nearly a second or more is written repeated, more times the longer it lasts. Shorter ones, as when thinking of what to say, are left alone.")
    }

    private func edit(_ change: (inout AppRules) -> Void) {
        var rules = AppRules(json: appRules)
        change(&rules)
        appRules = rules.json
    }

    /// Starts as everywhere else, to change from there.
    private func add(_ id: String, _ name: String) {
        guard !AppRules(json: appRules).rules.contains(where: { $0.id == id }) else { return }
        edit { $0.set(AppRule(id: id, name: name, writing: Writing(style: Style(rawValue: style) ?? .asIs, drawnOut: drawnOut))) }
    }

    /// The apps open now with windows of their own and no rule yet.
    private var openApps: [(id: String, name: String)] {
        let ruled = Set(AppRules(json: appRules).rules.map(\.id))
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, let name = app.localizedName,
                  id != Bundle.main.bundleIdentifier, !ruled.contains(id), seen.insert(id).inserted else { return nil }
            return (id, name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = tr("Añadir", "Add")
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        add(id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }

    private var callAudioLine: String {
        switch CallRecorder.Source(rawValue: callAudio) ?? .call {
        case .call: return tr("Tu voz y la app de la llamada: Teams, Meet, Zoom…", "Your voice and the call's app: Teams, Meet, Zoom…")
        case .everything: return tr("Tu voz y todo lo que suene, también la música", "Your voice and whatever plays, music too")
        case .off: return tr("Con cascos, a los demás no se les oye", "With headphones, the others aren't heard")
        }
    }

    private var chatReadingLine: String {
        switch ChatReading(rawValue: chatReading) ?? .gist {
        case .gist:
            return model.modelAvailable ? tr("Sus frases clave; las cortas, enteras", "Its key sentences; short ones in full")
                : tr("Sin Apple Intelligence: el principio y el final", "Without Apple Intelligence: the start and the end")
        case .claude: return tr("Cada mensaje se lo pide en una línea", "Each message asks for it in a line")
        case .whole: return tr("Sin el código ni las tablas", "Without the code and the tables")
        }
    }

    private var chatSendingLine: String {
        switch ChatSending(rawValue: chatSending) ?? .word {
        case .word: return tr("Hasta entonces, solo se escribe", "Until then it is only written")
        case .quiet: return tr("Tras 2,5 s de silencio, o al decir «enviar»", "After 2.5 s of silence, or on “send”")
        case .quietLonger: return tr("Tras 4 s de silencio, o al decir «enviar»", "After 4 s of silence, or on “send”")
        }
    }

    private var chat: some View {
        Card {
            SettingRow("bubble.left.and.bubble.right", tr("Charla: qué te lee de Claude", "Chat: what it reads you"), chatReadingLine) {
                ValueMenu(options: ChatReading.allCases.map { ($0.rawValue, $0.title) }, selection: $chatReading)
            }
            .help(tr("La charla se empieza en el panel de la barra de menús. Hablas y cada frase se escribe en Claude; «enviar» la manda y Musita te lee la respuesta. Otras órdenes: «borra eso», «pausa», «sigue», «repite», «léemela entera», «termina la charla». Funciona con las sesiones de Code de la app de Claude.",
                     "A chat is started from the menu bar panel. You speak and each phrase is written in Claude; “send” sends it and Musita reads you the answer. Other orders: “delete that”, “pause”, “resume”, “repeat”, “read it all”, “end chat”. It works with the Code sessions of the Claude app."))
            SettingRow("paperplane", tr("Enviar", "Send"), chatSendingLine) {
                ValueMenu(options: ChatSending.allCases.map { ($0.rawValue, $0.title) }, selection: $chatSending)
            }
            .help(tr("Al callarte, la píldora enseña el mensaje un momento y lo envía. Si sigues hablando o pulsas esc, no. Espera más si la frase se queda a medias, y si tocas el teclado no lo envía solo. Vale desde la próxima charla.",
                     "When you go quiet, the pill shows the message for a moment and sends it. If you go on talking or press esc, it doesn't. It waits longer if the phrase is left hanging, and if you touch the keyboard it doesn't send it by itself. It counts from the next chat."))
            SettingRow("text.badge.checkmark", tr("Esperar a «escribe»", "Wait for “start writing”"), tr("Tras cada respuesta, antes de escribir nada", "After each answer, before writing anything")) { Toggle("", isOn: $chatWaits) }
        }
    }

    @ViewBuilder private var voice: some View {
        if let advice = model.advice { performance(advice) }
        Card {
            SettingRow("mic", tr("Micrófono", "Microphone"), microphoneLine, dot: model.microphone == .granted ? nil : .orange) {
                if model.microphone != .granted {
                    Button(tr("Permitir", "Allow")) { model.requestMicrophone() }.buttonStyle(.mainAction)
                }
            }
            .help(tr("Mientras ves esta lista, Musita escucha cada entrada solo para medir su nivel: no se graba ni se guarda nada. Si el micrófono elegido se desconecta, se usa el del sistema.",
                     "While this list shows, Musita listens to each input only to measure its level: nothing is recorded or kept. If the chosen microphone is unplugged, the system's is used."))
            InputRow(title: tr("El del sistema", "System default"), detail: model.defaultInput?.name,
                     uid: model.defaultInput.flatMap { model.meters.measures($0) ? $0.uid : nil },
                     meters: model.meters, chosen: inputDevice.isEmpty) { inputDevice = "" }
            ForEach(model.inputs) { input in
                let measured = model.meters.measures(input)
                InputRow(title: input.name,
                         detail: measured ? nil : input.isPhone ? tr("iPhone · se mide al elegirlo", "iPhone · measured once chosen")
                             : tr("Bluetooth · se mide al elegirlo", "Bluetooth · measured once chosen"),
                         uid: measured ? input.uid : nil, meters: model.meters, chosen: inputDevice == input.uid) {
                    inputDevice = input.uid
                }
            }
            if !inputDevice.isEmpty, !model.inputs.contains(where: { $0.uid == inputDevice }) {
                InputRow(title: tr("No conectado", "Not connected"), detail: tr("Mientras, se usa el del sistema", "Meanwhile, the system's is used"),
                         uid: nil, meters: model.meters, chosen: true) {}
            }
        }
        .onChange(of: inputDevice) { model.chosenInputChanged() }
        .onAppear { model.showsMeters = true }
        .onDisappear { model.showsMeters = false }
        Card {
            SettingRow("phone.badge.waveform", tr("Transcribir llamadas", "Transcribe calls"), tr("Empieza y para sola; puedes cancelar", "Starts and stops by itself; you can cancel")) { Toggle("", isOn: $offerCalls) }
                .help(tr("Cuando una app usa el micrófono y suena a la vez, Musita entiende que es una llamada: un aviso arriba lo dice y a los 10 segundos empieza a transcribirla, salvo que pulses «Cancelar». Al colgar, avisa y deja de grabar a los 10 segundos, salvo que pulses «Seguir».",
                         "When an app uses the microphone and plays sound at once, Musita takes it for a call: a notice at the top says so and after 10 seconds it starts transcribing, unless you click “Cancel”. When you hang up it says so and stops recording after 10 seconds, unless you click “Keep going”."))
            SettingRow("person.2.wave.2", tr("Audio en las reuniones", "Audio in meetings"), callAudioLine) {
                ValueMenu(options: [(CallRecorder.Source.call.rawValue, tr("Micro y llamada", "Mic and call")),
                                    (CallRecorder.Source.everything.rawValue, tr("Micro y todo el Mac", "Mic and whole Mac")),
                                    (CallRecorder.Source.off.rawValue, tr("Solo el micro", "Mic only"))], selection: $callAudio)
            }
            .help(tr("Se aplica a la próxima reunión. La primera vez, macOS pide permiso para grabar el audio del sistema. La transcripción separa lo que dices tú de lo que dicen los demás. Avisa a los asistentes de que transcribes la llamada.",
                     "Applies to the next meeting. The first time, macOS asks for permission to record system audio. The transcript tells what you say from what the others say. Let the people in the call know you are transcribing it."))
            SettingRow("person.line.dotted.person", tr("Distinguir a las personas", "Tell people apart"), speakersLine) {
                Toggle("", isOn: Binding(get: { tellSpeakers && EngineLocator.speakerModel() != nil }, set: { model.setTellSpeakers($0) }))
                    .disabled(model.downloads.job(ModelCatalog.speakers) != nil)
            }
            .help(tr("La transcripción pone «Persona 1», «Persona 2»… en lugar de «Los demás», y también en una reunión presencial, donde el micrófono oye a todos. Hasta ocho voces; con cuatro o más puede contar a alguien dos veces. No sabe quién es cada uno ni guarda las voces. Se aplica a la próxima reunión.",
                     "The transcript says “Person 1”, “Person 2”… instead of “Others”, and in a meeting in a room too, where the microphone hears everybody. Up to eight voices; with four or more it may count somebody twice. It doesn't know who they are, nor keeps the voices. Applies to the next meeting."))
            if let job = model.downloads.job(ModelCatalog.speakers) {
                DownloadBar(title: tr("Descargando el modelo de voces", "Downloading the speaker model"), job: job) {
                    model.cancelDownload([ModelCatalog.speakers])
                }
                .padding(.horizontal, wide ? 12 : 9).padding(.vertical, 7)
            }
        }
        if model.canChat { chat }
        Card {
            SettingRow("cpu", tr("Motor", "Engine"), engineLine, dot: engineDot) {
                Segmented(options: [(EngineChoice.automatic.rawValue, "Auto"), (EngineChoice.cohere.rawValue, "Cohere"),
                                    (EngineChoice.whisper.rawValue, "Whisper")]
                                    + (AppleEngine.isAvailable ? [(EngineChoice.apple.rawValue, "Apple")] : []), selection: engineChoice)
            }
            .help([model.cohereProblem == nil
                ? tr("Auto usa Cohere Transcribe, el más preciso. Todos funcionan en este Mac.", "Auto uses Cohere Transcribe, the most accurate. They all run on this Mac.")
                : tr("Cohere Transcribe es el más preciso. Al elegirlo se descarga (\(Self.size(ModelCatalog.cohere))) y se usa cuando termina.", "Cohere Transcribe is the most accurate. Choosing it downloads it (\(Self.size(ModelCatalog.cohere))), and it is used once it's done."),
                AppleEngine.isAvailable
                ? tr("Apple es el modelo de voz que trae macOS: no hay que descargar nada, pero transcribe en un solo idioma, el elegido en Idioma o el del Mac, y no conoce el catalán.", "Apple is the speech model that comes with macOS: nothing to download, but it transcribes in one language, the one chosen in Language or the Mac's, and doesn't know Catalan.")
                : nil].compactMap { $0 }.joined(separator: " "))
            if model.status != .downloading, let job = model.downloads.job(ModelCatalog.cohere) {
                DownloadBar(title: tr("Descargando Cohere Transcribe", "Downloading Cohere Transcribe"), job: job) {
                    model.cancelDownload([ModelCatalog.cohere])
                }
                .padding(.horizontal, wide ? 12 : 9).padding(.vertical, 7)
            }
            if model.status == .downloading {
                DownloadBar(title: tr("Descargando el modelo para dictar", "Downloading the model to dictate"), job: model.engineDownload) {
                    model.cancelDownload(Settings.missingModels)
                }
                .padding(.horizontal, wide ? 12 : 9).padding(.vertical, 7)
            }
            SettingRow("shippingbox", tr("Modelo de Whisper", "Whisper model"), tr("Cuando el motor es Whisper", "When the engine is Whisper")) {
                ValueMenu(options: whisperOptions, selection: whisperChoice)
                    .disabled(downloading(ModelCatalog.mainWhisper) != nil)
            }
            .help(tr("Los marcados con ↓ se descargan al elegirlos y se usan cuando terminan.", "Those marked ↓ are downloaded when chosen, and used once they're done."))
            if let model = downloading(ModelCatalog.mainWhisper), let job = self.model.downloads.job(model) {
                DownloadBar(title: tr("Descargando Whisper \(model.title)", "Downloading Whisper \(model.title)"), job: job) {
                    self.model.cancelDownload([model])
                }
                .padding(.horizontal, wide ? 12 : 9).padding(.vertical, 7)
            }
            SettingRow("text.bubble", tr("Palabras en vivo", "Live words"), previewLine) {
                Toggle("", isOn: Binding(get: { livePreview && previewModel != nil }, set: { model.setLivePreview($0) }))
                    .disabled(model.downloads.job(ModelCatalog.preview) != nil)
            }
            .help(tr("Mientras hablas, un modelo ligero de Whisper escribe las últimas palabras sobre la píldora y todas en el panel de la barra de menús. El texto que se pega sigue saliendo del motor principal. Al activarlo por primera vez se descarga Whisper base (\(Self.size(ModelCatalog.preview))).", "While you speak, a light Whisper model writes the last words over the pill and all of them in the menu bar panel. The pasted text still comes from the main engine. Turning it on the first time downloads Whisper base (\(Self.size(ModelCatalog.preview)))."))
            if let job = model.downloads.job(ModelCatalog.preview) {
                DownloadBar(title: tr("Descargando el modelo de palabras en vivo", "Downloading the live words model"), job: job) {
                    model.cancelDownload([ModelCatalog.preview])
                }
                .padding(.horizontal, wide ? 12 : 9).padding(.vertical, 7)
            }
        }
    }

    @ViewBuilder private var learning: some View {
        Card {
            SettingRow("pencil.and.outline", tr("Aprender de mis correcciones", "Learn from my edits"), keepVoice ? tr("Cómo pronuncias lo que corriges, para entrenar", "How you say what you fix, for training")
                                          : tr("Necesita «Guardar mi voz para entrenar»", "Needs “Keep my voice for training”")) {
                Toggle("", isOn: $learn)
            }
            .help(tr("Después de pegar, Musita mira el campo de texto. Si corriges a mano una palabra que suena parecido, anota que así la pronuncias tú, con la grabación, para entrenar el modelo. No crea reglas de texto: hasta que se entrene, la palabra puede volver a salir mal, salvo que «Revisar nombres» la arregle. El campo se lee en este Mac y solo se guardan las palabras corregidas.",
                     "After pasting, Musita watches the text field. Fix by hand a word that sounds alike and it notes that this is how you say it, with the recording, to train the model. It makes no text rules: until it is trained, the word may come out wrong again, unless “Check names” puts it right. The field is read on this Mac and only the fixed words are kept."))
            SettingRow("person.wave.2", tr("Revisar nombres", "Check names"), namesLine) {
                Toggle("", isOn: Binding(get: { checkNames && namesModel != nil }, set: { model.setCheckNames($0) }))
                    .disabled(namesModel == nil && model.downloads.job(ModelCatalog.turbo) != nil)
            }
            .help(tr("Cuando Cohere escribe algo parecido a un nombre de tu diccionario o que ya corregiste, Whisper vuelve a oír ese trozo sabiendo tus nombres. Solo se cambia si oye el nombre justo ahí. Whisper ocupa unos 2 GB de memoria mientras se usa y se libera a los 10 minutos.",
                     "When Cohere writes something like a name in your dictionary, or one you fixed before, Whisper hears that stretch again knowing your names. It is changed only if it hears the name right there. Whisper takes about 2 GB of memory while in use and is let go after 10 minutes."))
            SettingRow("person.text.rectangle", tr("Ajustar a nombres en pantalla", "Match names on screen"), tr("Experimental · puede cambiar un nombre correcto", "Experimental · may change a right name")) {
                Toggle("", isOn: $matchNames)
            }
            .disabled(!learn)
            .help(tr("Escribe los nombres como aparecen en la conversación donde dictas: si allí pone «Mathieu», no pondrá «Matthieu», aunque lo hayas enseñado así. Manda el texto más cercano al campo. Se lee en este Mac y no se guarda.", "Spells names as they appear in the conversation you dictate into: if it says “Mathieu” there, it won't write “Matthieu”, even if you taught it so. The text nearest the field decides. It is read on this Mac and not kept."))
        }
        Card {
            SettingRow("waveform.badge.mic", tr("Guardar mi voz para entrenar", "Keep my voice for training"), tr("Experimental · cifrado · se borra a los 14 días", "Experimental · encrypted · deleted after 14 days")) {
                Toggle("", isOn: keepVoiceChoice)
            }
            .help(tr("Guarda en este Mac el audio de cada dictado con el texto final y las palabras que corriges, para entrenar los modelos con tu voz. Está cifrado con una clave del Llavero, no entra en las copias de Time Machine y se borra a los 14 días o al pasar de 2 GB. Al desactivarlo se borra todo.",
                     "Keeps on this Mac the audio of each dictation with the final text and the words you fix, to train the models on your voice. It is encrypted with a key in the Keychain, left out of Time Machine backups, and deleted after 14 days or past 2 GB. Turning it off deletes it all."))
            if keepVoice || model.voice.count > 0 {
                SettingRow("internaldrive", tr("Dictados guardados", "Kept dictations"), voiceLine) {
                    Button(tr("Borrar…", "Delete…")) { confirmingVoice = true }.buttonStyle(.action).disabled(model.voice.count == 0)
                }
            }
        }
        if NightTraining.isPossible || model.isPreview { training }
        Card {
            SettingRow("sparkles", tr("Modelo de lenguaje", "Language model"), tr("Para los estilos y los resúmenes", "For styles and summaries"),
                       dot: model.modelAvailable ? .green : .secondary) {
                Text(model.modelAvailable ? tr("En este Mac", "On this Mac") : tr("No disponible", "Not available")).font(.ui(.small)).foregroundStyle(Color.quiet)
            }
            .help(tr("El modelo de lenguaje de macOS 26 y posteriores. Necesita Apple Intelligence activado.", "The language model built into macOS 26 and later. It needs Apple Intelligence turned on."))
        }
    }

    /// The switch to learn the user's voice, how it is going and the way back.
    private var training: some View {
        Card {
            SettingRow("moon.zzz", tr("Aprender mi voz", "Learn my voice"), trainingLine) {
                if case .failed = model.training.phase {
                    Button(tr("Reintentar", "Try Again")) { model.training.tryAgain() }.buttonStyle(.action)
                }
                Toggle("", isOn: Binding(get: { trainAtNight || model.isPreview }, set: { on in
                    if on { confirmingTraining = true } else { model.setTraining(false) }
                }))
            }
            .help(tr("Entrena el motor con el que dictas, Cohere Transcribe o Whisper turbo, con tus dictados y tus correcciones mientras no usas el Mac, enchufado y con la tapa abierta. Si tocas algo, para al momento. El modelo nuevo se queda solo si se equivoca menos contigo sin empeorar en general en español e inglés, y con Whisper tampoco en catalán; entonces se borra el audio del que aprendió. Cohere tarda unos minutos; Whisper, más de una hora.",
                     "Trains the engine you dictate with, Cohere Transcribe or Whisper turbo, on your dictations and your fixes while you aren't using the Mac, plugged in and with the lid open. Touch anything and it stops at once. The new model stays only if it makes fewer mistakes with you and is no worse at Spanish and English in general, nor at Catalan with Whisper; then the audio it learned from is deleted. Cohere takes a few minutes; Whisper, over an hour."))
            if case let .fetching(done) = model.training.phase {
                ProgressView(value: done).progressViewStyle(.linear).controlSize(.small).padding(.horizontal, 12).padding(.bottom, 8)
            }
            if model.training.hasLearned || model.training.log.nights.last != nil {
                SettingRow("checkmark.seal", tr("Último entrenamiento", "Last training"), lastNightLine) {
                    if model.training.hasLearned || model.isPreview {
                        Button(tr("Volver al original…", "Use Original…")) { confirmingOriginal = true }.buttonStyle(.action)
                    }
                }
            }
        }
    }

    private var trainingLine: String {
        switch model.training.phase {
        case .off: return tr("Experimental · entrena cuando no usas el Mac", "Experimental · trains while you're away")
        case let .fetching(done): return tr("Descargando lo necesario · \(Int(done * 100)) %", "Downloading what it needs · \(Int(done * 100))%")
        case let .failed(why): return why
        case let .training(done): return tr("Entrenando · \(Int(done * 100)) %", "Training · \(Int(done * 100))%")
        case .examining: return tr("Comprobando si acierta más", "Checking whether it does better")
        case .waiting where Settings.teachable == nil: return tr("Solo si dictas con Cohere o Whisper turbo", "Only if you dictate with Cohere or Whisper turbo")
        case .waiting(nil): return tr("Activado", "On")
        case let .waiting(.voice(minutes, needed)): return tr("\(minutes) de \(needed) min de voz nueva", "\(minutes) of \(needed) min of new voice")
        case .waiting(.power): return tr("Listo, cuando enchufes el Mac", "Ready, once the Mac is plugged in")
        case .waiting(.lid): return tr("Listo, con la tapa abierta", "Ready, with the lid open")
        case .waiting(.use): return tr("Listo, cuando dejes el Mac 10 minutos", "Ready, once the Mac is left alone 10 min")
        case .waiting(.memory): return tr("Falta memoria: cierra alguna app", "Not enough memory: close some app")
        case .waiting(.throttled): return tr("Espera: ahorro de energía o Mac caliente", "Waiting: low power mode or a hot Mac")
        }
    }

    /// "28 dic · 45 → 30 fallos en 900 palabras".
    private var lastNightLine: String {
        guard let night = model.training.log.nights.last else { return tr("En uso", "In use") }
        let day = night.date.formatted(.dateTime.day().month(.abbreviated))
        let change = tr("\(night.before.errors) → \(night.after.errors) fallos en \(night.before.words) palabras",
                        "\(night.before.errors) → \(night.after.errors) mistakes in \(night.before.words) words")
        return night.accepted ? "\(day) · \(change)" : tr("\(day) · no mejoraba, descartado", "\(day) · no better, dropped")
    }

    @ViewBuilder private var privacy: some View {
        Card {
            SettingRow("clock.arrow.circlepath", tr("Guardar historial", "Keep history"), tr("Solo texto", "Text only")) {
                Segmented(options: [("forever", tr("Siempre", "Always")), ("month", "30 d"), ("day", "24 h"), ("off", tr("No", "Off"))], selection: retentionChoice)
            }
            .help(tr("El historial es un archivo en este Mac que solo tu usuario puede leer. El audio no se guarda, salvo con «Guardar mi voz para entrenar» en Aprendizaje.", "The history is a file on this Mac that only your user can read. Audio isn't saved unless “Keep my voice for training” is on in Learning."))
            SettingRow("doc.on.clipboard", tr("Historial del portapapeles", "Clipboard history"), tr("Texto, imágenes y archivos · \(Hotkey(rawValue: hotkey)?.keyCap ?? "⌘") + ← →", "Text, images and files · \(Hotkey(rawValue: hotkey)?.keyCap ?? "⌘") + ← →")) {
                Toggle("", isOn: $clipboardHistory)
            }
            .help(tr("Guarda lo que copias, junto a los dictados, el mismo tiempo que el historial. Se salta lo que los gestores de contraseñas marcan como oculto. Mantén la tecla de dictado y pulsa ← o → para elegir uno; al soltar, se pega.", "Keeps what you copy next to the dictations, for as long as the history. What password managers mark as concealed is skipped. Hold the dictation key and press ← or → to pick one; let go to paste it."))
            SettingRow("trash", tr("Borrar historial", "Clear history"), tr("\(model.history.count) dictados · \(model.clips.count) copias", "\(model.history.count) dictations · \(model.clips.count) copies")) {
                Button(tr("Borrar…", "Clear…")) { confirmingClear = true }.buttonStyle(.action).disabled(model.history.isEmpty && model.clips.isEmpty)
            }
        }
        assistants
        Card {
            SettingRow("folder", tr("Archivos", "Files"), tr("Solo tiempos; nunca lo que dijiste", "Timings only; never what you said")) {
                Button(tr("Registro", "Log")) { NSWorkspace.shared.open(Log.url) }.buttonStyle(.action)
                Button(tr("Modelos", "Models")) { NSWorkspace.shared.open(EngineLocator.modelsFolder) }.buttonStyle(.action)
            }
        }
        Text(connected.isEmpty ? tr("Musita \(Self.version) · Nada sale de este Mac", "Musita \(Self.version) · Nothing leaves this Mac")
            : tr("Musita \(Self.version) · Solo sale el texto que pidas desde tu IA", "Musita \(Self.version) · Only the text you ask your AI for leaves"))
            .font(.ui(.small))
            .foregroundStyle(Color.quiet)
            .padding(.top, 2)
    }

    /// Which AI assistants may read the meetings and have files transcribed, and whether they may
    /// read the rest too and change things.
    private var assistants: some View {
        Card {
            ForEach(Assistant.allCases.filter(\.isInstalled)) { assistant in
                SettingRow("sparkles", tr("Usar desde \(assistant.title)", "Use from \(assistant.title)"), assistantLine(assistant),
                           dot: toReopen.contains(assistant) ? .orange : connected.contains(assistant) ? .green : nil) {
                    Toggle("", isOn: Binding(get: { connected.contains(assistant) }, set: { set(assistant, $0) }))
                }
            }
            SettingRow("terminal", "Claude Code", tr("Pega el comando en la Terminal", "Paste the command in Terminal")) {
                Button(copiedCommand ? tr("Copiado", "Copied") : tr("Copiar", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Assistant.claudeCodeCommand, forType: .string)
                    copiedCommand = true
                }
                .buttonStyle(.action)
            }
            SettingRow("text.magnifyingglass", tr("Leer también mis dictados", "Read my dictations too"),
                       tr("Con diccionario, ajustes y registro · llegan a tu IA", "With dictionary, settings and log · they reach your AI")) {
                Toggle("", isOn: $assistantsReadMore)
            }
            SettingRow("doc.on.clipboard", tr("Leer el portapapeles", "Read the clipboard history"),
                       tr("Todo lo copiado, incluso contraseñas · llega a tu IA", "All you copied, even passwords · it reaches your AI")) {
                Toggle("", isOn: $assistantsReadClipboard)
            }
            SettingRow("slider.horizontal.3", tr("Controlar Musita", "Control Musita"),
                       tr("Cambia ajustes · te pregunta antes de grabar o borrar", "Changes settings · asks you before recording or deleting")) {
                Toggle("", isOn: $assistantsControl)
            }
        }
        .help(tr("Tu IA podrá leer las transcripciones de tus reuniones y pedirle a Musita que transcriba un audio de este Mac. El audio no sale del Mac; el texto que lea sí llega a esa IA. Con «Leer también mis dictados» lee además tus dictados, el diccionario, los fragmentos, los ajustes, el registro y lo que Musita está haciendo. Con «Leer el portapapeles» lee el historial de lo que copias en cualquier app; lo que un gestor de contraseñas marca como secreto no se guarda, pero una contraseña copiada de otro sitio sí. Con «Controlar Musita» cambia ajustes, el diccionario y los fragmentos, y puede empezar una reunión; antes de grabar, borrar, descargar o añadir un fragmento o una corrección, Musita te lo pregunta arriba en la pantalla.",
                 "Your AI will be able to read your meetings' transcripts and have Musita transcribe an audio file on this Mac. The audio doesn't leave the Mac; the text it reads does reach that AI. With “Read my dictations too” it also reads your dictations, the dictionary, the snippets, the settings, the log and what Musita is doing. With “Read the clipboard history” it reads the history of what you copy in any app; what a password manager marks as secret isn’t kept, but a password copied from anywhere else is. With “Control Musita” it changes settings, the dictionary and the snippets, and can start a meeting; before recording, deleting, downloading or adding a snippet or a correction, Musita asks you at the top of the screen."))
        .alert(tr("No se ha podido cambiar", "It couldn't be changed"), isPresented: Binding(get: { assistantProblem != nil }, set: { if !$0 { assistantProblem = nil } })) {
        } message: {
            Text(assistantProblem ?? "")
        }
    }

    private func assistantLine(_ assistant: Assistant) -> String {
        if toReopen.contains(assistant) { return tr("Cierra y abre \(assistant.title) para aplicarlo", "Quit and reopen \(assistant.title) to apply") }
        return tr("Lee tus reuniones y transcribe audios", "Reads your meetings, transcribes audio")
    }

    private func set(_ assistant: Assistant, _ on: Bool) {
        do {
            if on { try assistant.connect() } else { try assistant.disconnect() }
            toReopen.insert(assistant)
        } catch {
            assistantProblem = error.localizedDescription
        }
        connected = Set(Assistant.allCases.filter(\.isConnected))
    }

    /// How long dictating takes here, and what to change so it feels right on this Mac.
    @ViewBuilder private func performance(_ advice: PerformanceAdvisor.Advice) -> some View {
        Card {
            SettingRow(tierSymbol(advice.tier), tr("Rendimiento", "Performance"), performanceLine(advice), dot: tierDot(advice)) {
                Text(advice.tier.title).font(.ui(.small)).foregroundStyle(Color.quiet)
            }
            .help(tr("Mide lo que tardas en tener el texto desde que sueltas la tecla, en tus últimos dictados con este motor. Por debajo de \(PerformanceAdvisor.seconds(PerformanceAdvisor.fast)) no se nota; por encima de \(PerformanceAdvisor.seconds(PerformanceAdvisor.slow)), sí. Solo se guardan tiempos.",
                     "Measures how long the text takes after you release the key, over your last dictations with this engine. Under \(PerformanceAdvisor.seconds(PerformanceAdvisor.fast)) it isn't felt; over \(PerformanceAdvisor.seconds(PerformanceAdvisor.slow)), it is. Only timings are kept."))
            ForEach(advice.suggestions) { suggestion in
                SettingRow(suggestion.speedsUp ? "hare" : "sparkles", suggestion.title, suggestion.detail) {
                    Button(tr("Aplicar", "Apply")) { apply(suggestion) }.buttonStyle(.action)
                    Button { model.settle(suggestion) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.action)
                        .help(tr("No volver a sugerirlo", "Don't suggest it again"))
                }
                .help(suggestion.detail)
            }
        }
    }

    private func apply(_ suggestion: PerformanceAdvisor.Suggestion) {
        switch suggestion.change {
        case let .engine(value): if let choice = EngineChoice(rawValue: value) { model.choose(engine: choice) }
        case let .whisperModel(value): model.choose(whisperModel: value)
        case let .learn(value): learn = value
        case let .matchNames(value): matchNames = value
        }
        Log.write("performance: applied \(suggestion.id)")
        model.settle(suggestion)
    }

    private func performanceLine(_ advice: PerformanceAdvisor.Advice) -> String {
        let machine = model.machine.description
        guard advice.measured else {
            return tr("Midiendo (\(advice.summary.count) de \(LatencySummary.enough) dictados) · \(machine)",
                      "Measuring (\(advice.summary.count) of \(LatencySummary.enough) dictations) · \(machine)")
        }
        let wait = PerformanceAdvisor.seconds(advice.summary.medianWait)
        return tr("\(wait) de espera media · \(machine)", "\(wait) average wait · \(machine)")
    }

    private func tierSymbol(_ tier: PerformanceTier) -> String {
        switch tier {
        case .light: return "gauge.with.dots.needle.0percent"
        case .balanced: return "gauge.with.dots.needle.50percent"
        case .full: return "gauge.with.dots.needle.100percent"
        }
    }

    private func tierDot(_ advice: PerformanceAdvisor.Advice) -> Color? {
        guard advice.measured else { return nil }
        switch advice.tier {
        case .light: return .red
        case .balanced: return .orange
        case .full: return .green
        }
    }

    // MARK: Pieces

    /// Turning it off deletes the recordings, so it asks first when there are any.
    private var keepVoiceChoice: Binding<Bool> {
        Binding(get: { keepVoice }, set: { on in
            if !on, model.controller.voiceUsage().count > 0 { confirmingVoiceOff = true } else { keepVoice = on }
        })
    }

    /// A shorter retention deletes at once what is older, so it asks first when there is any.
    private var retentionChoice: Binding<String> {
        Binding(get: { retention }, set: { value in
            guard value != retention, let chosen = HistoryStore.Retention(rawValue: value) else { return }
            let losses = model.losses(changingTo: chosen)
            if losses.dictations + losses.copies > 0 { shorterRetention = chosen } else { retention = value }
        })
    }

    private func lossLine(_ shorter: HistoryStore.Retention) -> String {
        let (dictations, copies) = model.losses(changingTo: shorter)
        let what = tr("\(dictations) dictados y \(copies) copias del portapapeles", "\(dictations) dictations and \(copies) clipboard copies")
        return shorter == .off
            ? tr("Se pierden \(what) al salir de Musita, y también de las copias de seguridad. No se puede deshacer.",
                 "\(what) are lost when Musita quits, and from the backups too. This can't be undone.")
            : tr("Se borran ahora \(what), también de las copias de seguridad. No se puede deshacer.",
                 "\(what) are deleted now, from the backups too. This can't be undone.")
    }

    /// "12 · 4 min · 8 MB"
    private var voiceLine: String {
        let minutes = model.voice.minutes < 1 ? "<1" : String(Int(model.voice.minutes.rounded()))
        let size = ByteCountFormatter.string(fromByteCount: Int64(model.voice.bytes), countStyle: .file)
        return "\(model.voice.count) · \(minutes) min · \(size)"
    }

    private var namesModel: String? { EngineLocator.namesModel().map { Self.short($0.lastPathComponent) } }

    private var namesLine: String {
        if namesModel == nil, model.downloads.job(ModelCatalog.turbo) != nil { return tr("Se activa al terminar la descarga", "Turns on once the download is done") }
        guard let namesModel else {
            return tr("Al activarlo se descarga Whisper turbo (\(Self.size(ModelCatalog.turbo)))", "Turning it on downloads Whisper turbo (\(Self.size(ModelCatalog.turbo)))")
        }
        return checkNames ? tr("Con Whisper \(namesModel), si dictas con Cohere", "With Whisper \(namesModel), if you dictate with Cohere") : tr("Apagado", "Off")
    }

    private var speakersLine: String {
        if model.downloads.job(ModelCatalog.speakers) != nil { return tr("Se activa al terminar la descarga", "Turns on once the download is done") }
        guard EngineLocator.speakerModel() != nil else {
            return tr("Al activarlo se descarga un modelo (\(Self.size(ModelCatalog.speakers)))", "Turning it on downloads a model (\(Self.size(ModelCatalog.speakers)))")
        }
        return tellSpeakers ? tr("«Persona 1», «Persona 2»…", "“Person 1”, “Person 2”…") : tr("Apagado", "Off")
    }

    private var previewModel: String? { EngineLocator.previewModel().map { Self.short($0.lastPathComponent) } }

    private var previewLine: String {
        if model.downloads.job(ModelCatalog.preview) != nil { return tr("Se activa al terminar la descarga", "Turns on once the download is done") }
        guard let previewModel else {
            return tr("Al activarlo se descarga Whisper base (\(Self.size(ModelCatalog.preview)))", "Turning it on downloads Whisper base (\(Self.size(ModelCatalog.preview)))")
        }
        return livePreview ? tr("Con Whisper \(previewModel)", "With Whisper \(previewModel)") : tr("Apagado", "Off")
    }

    /// The engine picker: a choice whose models aren't here is fetched first, and only then made.
    private var engineChoice: Binding<String> {
        Binding(get: { engine }, set: { value in
            guard let choice = EngineChoice(rawValue: value) else { return }
            model.choose(engine: choice)
        })
    }

    /// The models on disk, then the ones Musita can fetch, with ↓ and their size.
    private var whisperOptions: [(String, String)] {
        let installed = model.whisperModels
        let fetchable = ModelCatalog.mainWhisper.filter { !installed.contains($0.file) }
        return [("", installed.isEmpty ? tr("Ninguno instalado", "None installed") : tr("Predeterminado", "Default"))]
            + installed.map { ($0, Self.short($0)) }
            + fetchable.map { ($0.file, "↓ \($0.title) · \(Self.size($0))") }
    }

    private var whisperChoice: Binding<String> {
        Binding(get: { whisperModel }, set: { value in
            model.choose(whisperModel: value)
        })
    }

    /// The first of `models` being fetched now.
    private func downloading(_ models: [DownloadableModel]) -> DownloadableModel? {
        models.first { model.downloads.job($0) != nil }
    }

    private static func size(_ model: DownloadableModel) -> String {
        ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)
    }

    private var engineLine: String {
        switch model.status {
        case let .ready(engine): return engine
        case .loading: return tr("Cargando el modelo…", "Loading the model…")
        case .downloading: return tr("Descargando el modelo…", "Downloading the model…")
        case .noModel: return tr("Falta el modelo: elige uno para descargarlo", "No model yet: choose one to download it")
        case let .failed(why): return why
        }
    }

    private var microphoneLine: String {
        model.microphone == .granted
            ? tr("Habla: la barra que se mueve es la que te oye", "Speak: the bar that moves is the one hearing you")
            : tr("Da acceso al micrófono para ver el nivel", "Allow microphone access to see the level")
    }

    /// The website says how to donate, so that can change without a new version.
    private static let donations = URL(string: "https://taguirrer.github.io/musita/#donate")!

    private var updateHelp: String {
        guard let checkout = Updater.checkout else {
            return tr("Busca versiones nuevas en GitHub cada pocas horas, las descarga y las instala sin interrumpir un dictado. No envía nada sobre ti ni sobre tu Mac.",
                      "Looks for new versions on GitHub every few hours, downloads them and installs them without interrupting a dictation. It sends nothing about you or your Mac.")
        }
        return tr("Busca commits nuevos en origin/\(updateBranch) de \(checkout.path), los compila e instala sin interrumpir un dictado. Si la carpeta está en otra rama o tiene cambios, no la toca.",
                  "Looks for new commits on origin/\(updateBranch) of \(checkout.path), builds them and installs them without interrupting a dictation. If the folder is on another branch or has changes, it's left alone.")
    }

    /// Origin's branches, and the chosen one even if origin no longer has it.
    private var branchOptions: [(String, String)] {
        var names = updater.branches
        if !names.contains(updateBranch) { names.insert(updateBranch, at: 0) }
        return names.map { ($0, $0) }
    }

    private var updateDot: Color? {
        switch (updater.phase, updater.outcome) {
        case (.idle, .upToDate?): return .green
        case (.idle, .buildFailed?), (.idle, .checkFailed?): return .red
        case (.idle, .refused?): return .orange
        case (.idle, nil): return nil
        default: return .orange
        }
    }

    private var engineDot: Color {
        switch model.status {
        case .ready: return .green
        case .loading, .downloading, .noModel: return .orange
        case .failed: return .red
        }
    }

    private var pasteDetail: String {
        switch model.control {
        case .none: return tr("Ahora pegas tú, con ⌘V", "For now you paste, with ⌘V")
        case .someApps: return tr("Solo en las apps que elegiste; en las demás, ⌘V", "Only in the apps you chose; ⌘V in the others")
        case .allApps: return tr("En cualquier app, donde está el cursor", "In any app, where the cursor is")
        }
    }

    /// What holding the key does, and the price of a key other apps use.
    private var hotkeyDetail: String {
        let key = Hotkey(rawValue: hotkey) ?? .rightCommand
        return key.isTakenFromApps ? tr("Mantén para hablar · las demás apps pierden «\(key.keyCap)»", "Hold to talk · other apps lose “\(key.keyCap)”") : tr("Mantén para hablar · dos toques para fijar", "Hold to talk · tap twice to lock")
    }

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    /// "ggml-large-v3-turbo.bin" → "large-v3-turbo".
    private static func short(_ model: String) -> String {
        model.replacingOccurrences(of: "ggml-", with: "").replacingOccurrences(of: ".bin", with: "")
    }
}

/// The dictation key, drawn as a key. Click it, then press any key to make that the dictation
/// key; Escape, a second click or leaving the window keeps the one there was.
private struct KeyRecorder: View {
    @Binding var rawValue: String
    /// Told when listening for a new key starts and ends, so pressing the current key in the
    /// meantime doesn't start a dictation.
    let onListening: (Bool) -> Void
    @State private var listening = false
    @State private var monitor: Any?

    private var hotkey: Hotkey { Hotkey(rawValue: rawValue) ?? .rightCommand }

    var body: some View {
        Button { listening ? stop() : start() } label: {
            Text(listening ? tr("Pulsa una tecla…", "Press a key…") : hotkey.keyCap)
                .font(.ui(.control, listening ? .regular : .semibold))
                .foregroundStyle(listening ? Color.quiet : Color.primary)
                .padding(.horizontal, 9)
                .frame(minWidth: 28)
                .frame(height: Metrics.control)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                    if listening {
                        shape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    } else {
                        shape.fill(Color.raised)
                        shape.strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.75)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(listening ? tr("Pulsa la tecla con la que dictar. Esc cancela.", "Press the key to dictate with. Esc cancels.") : tr("\(hotkey.title) · haz clic para cambiarla", "\(hotkey.title) · click to change"))
        .animation(.easeOut(duration: 0.12), value: listening)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
        .onDisappear { stop() }
    }

    private func start() {
        guard monitor == nil else { return }
        listening = true
        onListening(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            switch event.type {
            case .keyDown:
                let code = Int64(event.keyCode)
                if code == Int64(kVK_Escape) { stop(); return nil }
                if !Hotkey.refused.contains(code) { choose(code) }
                return nil
            case .flagsChanged:
                let key = Hotkey(keyCode: Int64(event.keyCode))
                // A modifier counts when it goes down, not when it comes back up.
                if key.isModifier, UInt64(event.modifierFlags.rawValue) & key.flagMask != 0 { choose(key.keyCode) }
                return nil
            default:
                return event
            }
        }
    }

    private func choose(_ code: Int64) {
        rawValue = Hotkey(keyCode: code).rawValue
        stop()
    }

    private func stop() {
        guard listening else { return }
        listening = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        // The key just pressed is still on its way up: let it go by before listening again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onListening(false) }
    }
}

/// A group of rows on a faint rounded panel, hairlines between them.
private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        _VariadicView.Tree(Rows()) { content }
            .card()
    }

    /// Puts a hairline between the rows, however many the card was given.
    private struct Rows: _VariadicView_MultiViewRoot {
        func body(children: _VariadicView.Children) -> some View {
            VStack(spacing: 0) {
                ForEach(children) { child in
                    child
                    if child.id != children.last?.id { Divider().opacity(0.45).padding(.leading, 38) }
                }
            }
        }
    }
}

/// One setting: a glyph, its name, a line about it, and the control.
private struct SettingRow<Control: View>: View {
    let symbol: String
    let title: String
    let detail: String?
    var dot: Color?
    @ViewBuilder var control: Control
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.wide) private var wide

    init(_ symbol: String, _ title: String, _ detail: String?, dot: Color? = nil, @ViewBuilder control: () -> Control) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.dot = dot
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.ui(wide ? .body : .control))
                .foregroundStyle(Color.quiet)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.ui(wide ? .body : .control))
                if let detail {
                    HStack(spacing: 4) {
                        if let dot { Circle().fill(dot).frame(width: 5, height: 5) }
                        Text(detail).font(.ui(wide ? .small : .small)).foregroundStyle(Color.quiet).lineLimit(1)
                    }
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            HStack(spacing: 6) { control }.fixedSize()
        }
        .padding(.horizontal, wide ? 12 : 9)
        .frame(minHeight: (detail == nil ? 32 : 38) + (wide ? 8 : 0))
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(Rectangle())
    }
}

/// An app with its own way of writing: its style, whether drawn-out vowels are written, and a
/// ✕ to go back to what the rest use.
private struct AppRuleRow: View {
    let rule: AppRule
    let styles: [(String, String)]
    let drawnOutHelp: String
    let change: (AppRule) -> Void
    let remove: () -> Void
    @Environment(\.wide) private var wide

    var body: some View {
        HStack(spacing: 9) {
            icon.frame(width: 20, height: 20)
            Text(rule.name).font(.ui(wide ? .body : .control)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 6)
            HStack(spacing: 8) {
                ValueMenu(options: styles.contains { $0.0 == rule.writing.style.rawValue } ? styles
                            : styles + [(rule.writing.style.rawValue, rule.writing.style.title)],
                          selection: Binding(get: { rule.writing.style.rawValue }, set: { raw in
                              guard let style = Style(rawValue: raw) else { return }
                              update { $0.style = style }
                          }))
                Button { update { $0.drawnOut.toggle() } } label: {
                    Text(tr("siii", "nooo"))
                        .font(.ui(.control, rule.writing.drawnOut ? .semibold : .regular))
                        .foregroundStyle(rule.writing.drawnOut ? Color.white : Color.quiet)
                        .padding(.horizontal, 9)
                        .frame(height: Metrics.control)
                        .background(rule.writing.drawnOut ? Color.accentColor : Color.primary.opacity(0.07), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(drawnOutHelp)
                .accessibilityLabel(tr("Sonidos alargados", "Drawn-out sounds"))
                .accessibilityAddTraits(rule.writing.drawnOut ? .isSelected : [])
                Button(action: remove) {
                    Image(systemName: "xmark").font(.ui(.mini, .bold)).foregroundStyle(Color.quiet)
                        .frame(width: 16, height: Metrics.control).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tr("Quitar: se escribe como en el resto", "Remove: written as everywhere else"))
            }
            .fixedSize()
        }
        .padding(.horizontal, wide ? 12 : 9)
        .frame(minHeight: 34 + (wide ? 8 : 0))
    }

    @ViewBuilder private var icon: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            Image(systemName: "app.dashed").foregroundStyle(Color.quiet)
        }
    }

    private func update(_ edit: (inout Writing) -> Void) {
        var changed = rule
        edit(&changed.writing)
        change(changed)
    }
}

/// A microphone to choose, with how loud it is right now.
private struct InputRow: View {
    let title: String
    let detail: String?
    /// The device measured; nil for one that isn't connected.
    let uid: String?
    @ObservedObject var meters: InputMeters
    let chosen: Bool
    let choose: () -> Void
    @Environment(\.wide) private var wide

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 9) {
                Image(systemName: "checkmark")
                    .font(.ui(.small, .bold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(chosen ? 1 : 0)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.ui(wide ? .control : .control)).lineLimit(1).truncationMode(.middle)
                    if let detail {
                        Text(detail).font(.ui(wide ? .small : .small)).foregroundStyle(Color.quiet).lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 6)
                if let uid {
                    LevelMeter(level: meters.levels[uid], silent: meters.silent.contains(uid))
                }
            }
            .padding(.horizontal, wide ? 12 : 9)
            .frame(minHeight: (detail == nil ? 28 : 36) + (wide ? 4 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A microphone's level as a row of segments, green to red, like a mixer's; "No signal" when
/// it gives nothing at all.
private struct LevelMeter: View {
    /// RMS, 0...1; nil while it isn't being measured.
    let level: Float?
    let silent: Bool
    private static let segments = 14

    var body: some View {
        HStack(spacing: 6) {
            if silent {
                Text(tr("Sin señal", "No signal")).font(.ui(.small, .medium)).foregroundStyle(.orange)
            }
            HStack(spacing: 1.5) {
                ForEach(0..<Self.segments, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(index < lit ? color(index) : Color.primary.opacity(0.1))
                        .frame(width: 3, height: 9)
                }
            }
        }
        .animation(.linear(duration: 0.06), value: lit)
    }

    /// -60 dBFS (a quiet room) lights nothing, -12 (talking close) lights them all.
    private var lit: Int {
        guard let level, level > 0 else { return 0 }
        let decibels = 20 * log10(Double(level))
        return max(0, min(Self.segments, Int(((decibels + 60) / 48 * Double(Self.segments)).rounded())))
    }

    private func color(_ index: Int) -> Color {
        index >= Self.segments - 2 ? .red : index >= Self.segments - 4 ? .yellow : .green
    }
}

/// A row of choices in a capsule, the chosen one raised. With `glass` the chosen one is a
/// drop of Liquid Glass; with `keys` the choices are drawn as keyboard keys.
private struct Segmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var glass = false
    var keys = false
    /// Shown faint, and can't be picked.
    var disabled: Set<Value> = []
    @Environment(\.wide) private var wide

    init(options: [(Value, String)], selection: Binding<Value>, glass: Bool = false, keys: Bool = false, disabled: Set<Value> = []) {
        self.options = options.map { (value: $0.0, title: $0.1) }
        _selection = selection
        self.glass = glass
        self.keys = keys
        self.disabled = disabled
    }

    var body: some View {
        HStack(spacing: keys ? 3 : 1) {
            ForEach(options, id: \.value) { option in
                let chosen = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.ui(wide ? .control : .small, chosen ? .semibold : .regular))
                        .foregroundStyle(keys && chosen ? Color(nsColor: .windowBackgroundColor) : chosen ? Color.primary : Color.quiet)
                        .padding(.horizontal, keys ? 0 : (glass ? (wide ? 11 : 9) : (wide ? 8 : 6)))
                        .frame(minWidth: keys ? 22 : nil)
                        .frame(height: Metrics.control - (glass ? 0 : 4))
                        .background { if chosen { thumb } else if keys { keyOutline } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled.contains(option.value))
                .opacity(disabled.contains(option.value) ? 0.4 : 1)
            }
        }
        .padding(keys ? 0 : 2)
        .background { if !keys { Capsule().fill(Color.primary.opacity(0.06)) } }
        .animation(.easeOut(duration: 0.12), value: selection)
    }

    @ViewBuilder private var thumb: some View {
        if keys {
            RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Color.primary.opacity(0.88))
        } else if glass, #available(macOS 26.0, *) {
            Capsule().fill(Color.clear).glassEffect(.regular, in: Capsule())
        } else {
            Capsule().fill(Color.raised)
                .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
        }
    }

    private var keyOutline: some View {
        RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
    }
}

/// A pop-up menu that is only its value and a pair of chevrons.
private struct ValueMenu: View {
    let options: [(value: String, title: String)]
    @Binding var selection: String

    init(options: [(String, String)], selection: Binding<String>) {
        self.options = options.map { (value: $0.0, title: $0.1) }
        _selection = selection
    }

    var body: some View {
        Menu {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(options.first { $0.value == selection }?.title ?? "—").lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.ui(.mini, .medium)).foregroundStyle(Color.quiet)
            }
            .font(.ui(.control))
            .frame(height: Metrics.control)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(maxWidth: 150, alignment: .trailing)
    }
}

/// The switch at its smallest.
private struct SmallSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch).controlSize(.mini).labelsHidden()
    }
}
