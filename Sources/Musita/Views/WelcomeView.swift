import DictationCore
import Engines
import SwiftUI

/// The first time Musita opens: pick a model, dictate something, look over the settings suggested
/// for this Mac, and decide whether Musita may paste by itself. That comes last because it is optional and macOS warns about it in red:
/// by then Musita has shown that it works without.
/// The model keeps downloading through the other steps, so nobody waits in front of a bar.
struct WelcomeView: View {
    enum Step: Int, CaseIterable { case model, tryIt, setUp, paste }

    @ObservedObject var model: AppModel
    /// Only this step, opened from the window: nothing before or after it.
    private let alone: Bool
    @State private var step: Step
    @State private var choice: EngineChoice
    @State private var sample = ""
    @FocusState private var writing: Bool
    @AppStorage(Settings.Key.hotkey) private var hotkey = Hotkey.rightCommand.rawValue

    /// The page of settings: what is on when it is left is what stays.
    @State private var opensAtLogin: Bool
    @State private var extras: Set<StartingExtra>
    @AppStorage(Settings.Key.autoUpdate) private var autoUpdate = true

    /// Worked out once, like what is picked from it.
    @State private var recommended: EngineChoice
    private static let hasApple = AppleEngine.suits(language: nil)

    init(model: AppModel, step: Step = .model, alone: Bool = false) {
        self.model = model
        self.alone = alone
        _step = State(initialValue: step)
        // Opened again half way: the engine picked then.
        let recommended = ModelCatalog.recommended(machine: model.machine, spare: model.spare)
        _recommended = State(initialValue: recommended)
        _choice = State(initialValue: Settings.engine == .automatic || model.isPreview ? recommended : Settings.engine)
        // The page was already left once: as it was left, not as suggested.
        let settled = Settings.loginSettled && !model.isPreview
        _opensAtLogin = State(initialValue: settled ? AppModel.opensAtLogin : true)
        _extras = State(initialValue: Set(StartingExtra.allCases.filter {
            settled ? model.isOnOrComing($0) : $0.startsOn(model.machine, model.spare)
        }))
    }

    private var keyCap: String { (Hotkey(rawValue: hotkey) ?? .rightCommand).keyCap }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: showsOverrideSteps ? 16 : 22) {
                    VStack(spacing: 6) {
                        // The steps of the permission need the room.
                        if !showsOverrideSteps {
                            Image(nsImage: NSApp.applicationIconImage)
                                .resizable()
                                .frame(width: 72, height: 72)
                                .accessibilityHidden(true)
                        }
                        Text(title).font(.ui(.display, .bold))
                        Text(about)
                            .font(.ui(.body))
                            .foregroundStyle(Color.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.center)
                    switch step {
                    case .model: models
                    case .tryIt: tryIt
                    case .setUp: setUp
                    case .paste: paste
                    }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 28)
                .padding(.top, showsOverrideSteps ? 26 : 34)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer
        }
        .font(.ui(.body))
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.72))
    }

    private var showsOverrideSteps: Bool {
        step == .paste && ControlAccess.asksWhichApps && model.control != .allApps
    }

    private var title: String {
        switch step {
        case .model: return tr("Te damos la bienvenida a Musita", "Welcome to Musita")
        case .tryIt: return sample.isEmpty ? tr("Pruébalo", "Try it") : tr("Funciona", "It works")
        case .setUp: return tr("A la medida de este Mac", "Set up for this Mac")
        case .paste: return model.control == .allApps ? tr("Musita pega por ti", "Musita pastes for you") : tr("¿Que Musita pegue por ti?", "Let Musita paste for you?")
        }
    }

    private var about: String {
        switch step {
        case .model: return Self.hasApple
            ? tr("Hablas y el texto aparece donde está el cursor. Lo transcribe este Mac: tu voz no sale de él. Elige con qué motor empezar; puedes cambiarlo en Ajustes › Voz.",
                 "You speak and the text appears where the cursor is. This Mac does the transcribing: your voice never leaves it. Choose the engine to start with; you can change it in Settings › Voice.")
            : tr("Hablas y el texto aparece donde está el cursor. Lo transcribe este Mac: descarga un modelo ahora y después funciona sin conexión.",
                 "You speak and the text appears where the cursor is. This Mac does the transcribing: download a model now and it works offline from then on.")
        case .tryIt: return tr("Haz clic en el recuadro, mantén pulsada la tecla y di algo. Al soltarla, se escribe.",
                               "Click the box, hold the key and say something. Let go and it is written.")
        case .setUp:
            return tr("\(macLine). Lo que cabe bien ya está activado; cámbialo aquí o más tarde en Ajustes.",
                      "\(macLine). What fits well is already on; change it here, or later in Settings.")
        case .paste:
            return model.control == .allApps
                ? tr("Al soltar la tecla, el texto aparece donde está el cursor, en cualquier app.", "Let go of the key and the text appears where the cursor is, in any app.")
                : tr("Es opcional. Musita ya funciona en todas las apps: dictas y pegas con ⌘V. Con un permiso más, lo pega solo.",
                     "It is optional. Musita already works in every app: you dictate and paste with ⌘V. With one more permission it pastes by itself.")
        }
    }

    // MARK: Model

    private var models: some View {
        VStack(spacing: 10) {
            if Self.hasApple {
                option(.apple, nil, name: tr("El de macOS", "The one in macOS"),
                       points: tr("Empieza ya. Rápido y casi tan preciso como Cohere, en un solo idioma: el que elijas en Ajustes o el del Mac.",
                                  "Start right away. Fast and nearly as accurate as Cohere, in one language: the one chosen in Settings or the Mac's."))
            }
            option(.cohere, ModelCatalog.cohere, name: "Cohere Transcribe",
                   points: tr("El más preciso, también si mezclas idiomas. 14 idiomas, entre ellos español e inglés; no catalán.",
                              "The most accurate, also when you mix languages. 14 languages, Spanish and English among them; not Catalan."))
            option(.whisper, ModelCatalog.turbo, name: "Whisper",
                   points: tr("Ocupa menos memoria y entiende casi cualquier idioma, también catalán.",
                              "Takes less memory and understands nearly any language, Catalan included."))
            if !Self.hasApple {
                Text(tr("Puedes cambiarlo cuando quieras en Ajustes › Voz.", "You can change it any time in Settings › Voice."))
                    .font(.ui(.control))
                    .foregroundStyle(Color.quiet)
            }
        }
    }

    private func option(_ engine: EngineChoice, _ file: DownloadableModel?, name: String, points: String) -> some View {
        let chosen = choice == engine
        let here = !model.isPreview && ModelCatalog.missing(for: engine).isEmpty
        return Button { choice = engine } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.ui(.title))
                    .foregroundStyle(chosen ? Color.accentColor : Color.quiet)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(name).font(.ui(.body, .semibold))
                        if engine == recommended {
                            Text(tr("Recomendado para este Mac", "Recommended for this Mac"))
                                .font(.ui(.small, .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.13), in: Capsule())
                                .help(model.machine.description)
                        }
                    }
                    Text(points)
                        .font(.ui(.control))
                        .foregroundStyle(Color.quiet)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(file.map { here ? tr("Ya está aquí", "Already here") : ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file) }
                    ?? tr("Sin descargas", "No download"))
                    .font(.ui(.control))
                    .monospacedDigit()
                    .foregroundStyle(Color.quiet)
            }
            .padding(14)
            .card()
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Color.accentColor.opacity(chosen ? 0.9 : 0), lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    // MARK: Settings

    /// "Apple M5 · 16 GB de memoria · 389 GB libres en el disco".
    private var macLine: String {
        let memory = tr("\(model.machine.memoryGB) GB de memoria", "\(model.machine.memoryGB) GB of memory")
        let disk = model.spare.diskBytes.map { "\($0 / 1_000_000_000) GB" }
            .map { tr("\($0) libres en el disco", "\($0) free on the disk") }
        return [model.machine.chip, memory, disk].compactMap { $0 }.joined(separator: " · ")
    }

    private var setUp: some View {
        VStack(spacing: 12) {
            VStack(spacing: 0) {
                row("power", tr("Abrir al iniciar sesión", "Open at login"), tr("La tecla de dictado, siempre a mano.", "The dictation key, always at hand."), $opensAtLogin)
                if Updater.isAvailable || model.isPreview {
                    Divider().opacity(0.5)
                    row("arrow.triangle.2.circlepath", tr("Actualizar automáticamente", "Update automatically"),
                        tr("Las versiones nuevas se instalan solas, sin interrumpir un dictado.", "New versions install by themselves, without interrupting a dictation."), $autoUpdate)
                }
            }
            .card()
            VStack(spacing: 0) {
                ForEach(offered) { extra in
                    if extra != offered.first { Divider().opacity(0.5) }
                    self.extra(extra)
                }
            }
            .card()
        }
        .onChange(of: autoUpdate) { model.updater.autoUpdateChanged() }
    }

    private var offered: [StartingExtra] { model.extras(with: choice) }

    private func extra(_ extra: StartingExtra) -> some View {
        let isOn = Binding(get: { extras.contains(extra) }, set: { on in
            if on { extras.insert(extra) } else { extras.remove(extra) }
        })
        // Off because of the Mac, and not because it is the user's to decide.
        let tight = !extra.fits(model.machine, model.spare)
        switch extra {
        case .checkNames:
            return row("person.wave.2", tr("Revisar nombres", "Check names"),
                       tr("Whisper vuelve a oír los nombres dudosos. Descarga \(Self.size(ModelCatalog.turbo)) y usa 2 GB de memoria a ratos.",
                          "Whisper hears doubtful names again. Downloads \(Self.size(ModelCatalog.turbo)) and takes 2 GB of memory at times."), isOn, tight: tight)
        case .tellSpeakers:
            return row("person.line.dotted.person", tr("Distinguir a las personas en las reuniones", "Tell people apart in meetings"),
                       tr("«Persona 1», «Persona 2»… Descarga \(Self.size(ModelCatalog.speakers)).", "“Person 1”, “Person 2”… Downloads \(Self.size(ModelCatalog.speakers))."), isOn, tight: tight)
        case .learnVoice:
            return row("moon.zzz", tr("Aprender mi voz", "Learn my voice"),
                       tr("Experimental. Guarda tus dictados, cifrados y solo en este Mac, y entrena con ellos cuando no lo usas. Hasta 5,5 GB.",
                          "Experimental. Keeps your dictations, encrypted and only on this Mac, and trains on them while you're away. Up to 5.5 GB."), isOn, tight: tight)
        }
    }

    private static func size(_ model: DownloadableModel) -> String {
        ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)
    }

    private func row(_ symbol: String, _ title: String, _ about: String, _ isOn: Binding<Bool>, tight: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.ui(.title)).foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ui(.body, .semibold))
                Text(tight ? about + " " + tr("A este Mac le viene justo.", "It is a tight fit for this Mac.") : about)
                    .font(.ui(.control)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: Paste

    private var paste: some View {
        VStack(alignment: .leading, spacing: 0) {
            permission("keyboard", ControlAccess.name,
                       ControlAccess.asksWhichApps
                           ? tr("Para pegar, aprender de lo que corriges y leer los nombres de la ventana donde dictas.",
                                "To paste, learn from what you fix and read the names in the window you dictate in.")
                           : tr("Para pegar, aprender de lo que corriges y leer los nombres de la ventana donde dictas. En la lista que se abre, activa Musita.",
                                "To paste, learn from what you fix and read the names in the window you dictate in. In the list that opens, switch Musita on."),
                       done: model.control == .allApps, needed: false, button: tr("Abrir Ajustes", "Open Settings"), action: model.requestControl)
            if showsOverrideSteps {
                Divider().opacity(0.5)
                overrideSteps.padding(14)
            }
        }
        .card()
    }

    /// From macOS 27.3 the way through System Settings has a fork, and the button in front is the
    /// one that leaves Musita pasting in a few apps only.
    private var overrideSteps: some View {
        VStack(alignment: .leading, spacing: 9) {
            if model.control == .someApps {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
                    Text(tr("Ahora solo pega en las apps que elegiste. Para que pegue en todas:", "Right now it only pastes in the apps you chose. For it to paste in all of them:"))
                }
                numbered(1, tr("Abre Ajustes, quita Musita de la lista con el botón − y añádelo otra vez con +.", "Open Settings, remove Musita from the list with the − button and add it again with +."))
            } else {
                numbered(1, tr("Abre Ajustes. Si Musita no está en la lista, añádelo con el botón +.", "Open Settings. If Musita isn't in the list, add it with the + button."))
            }
            numbered(2, tr("macOS pregunta qué apps podrá controlar. Para que pegue en todas, elige el botón de la izquierda:", "macOS asks which apps it may control. For it to paste in all of them, choose the button on the left:"))
            HStack(spacing: 8) {
                sketch(tr("Anular protecciones del sistema", "Override System Protections"), right: true)
                Spacer(minLength: 4)
                sketch(tr("Cancelar", "Cancel"), right: false)
                sketch(tr("Seleccionar apps", "Choose Apps"), right: false)
            }
            .padding(9)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Radius.pane, style: .continuous))
            .padding(.leading, 27)
            .accessibilityHidden(true)
            numbered(3, tr("Sale un aviso rojo con todo lo que el permiso permitiría: fotos, correo, contraseñas… Si te parece bien, acepta cada punto y confirma abajo.",
                           "A red warning lists all the permission would allow: photos, mail, passwords… If you are fine with it, accept each item and confirm at the bottom."))
            Text(tr("De todo eso, Musita solo nota las teclas, pega y lee el texto de la ventana donde dictas; no abre tus fotos ni tu historial. Si no te convence, cancela: puedes activarlo más tarde en Ajustes › General.",
                    "Of all that, Musita only notices keys, pastes, and reads the text of the window you dictate in; it doesn't open your photos or your history. If you'd rather not, cancel: you can turn it on later in Settings › General."))
                .font(.ui(.control))
                .foregroundStyle(Color.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.ui(.control))
    }

    private func numbered(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(number)")
                .font(.ui(.small, .semibold))
                .frame(width: 18, height: 18)
                .background(Color.primary.opacity(0.08), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One of the dialog's buttons, drawn: the one to press stands out, the others are faded.
    private func sketch(_ title: String, right: Bool) -> some View {
        HStack(spacing: 5) {
            if right { Image(systemName: "checkmark").font(.ui(.small, .bold)).foregroundStyle(.green) }
            Text(title).lineLimit(1)
        }
        .font(.ui(.control, right ? .semibold : .regular))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(right ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Color.green.opacity(right ? 0.9 : 0), lineWidth: 1.5))
        .opacity(right ? 1 : 0.5)
    }

    private func permission(_ symbol: String, _ title: String, _ why: String, done: Bool, needed: Bool, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.ui(.heading)).foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ui(.body, .semibold))
                Text(why).font(.ui(.control)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if done {
                Image(systemName: "checkmark.circle.fill").font(.ui(.title)).foregroundStyle(.green)
                    .accessibilityLabel(tr("Permitido", "Allowed"))
            } else {
                Button(button, action: action).buttonStyle(needed ? .mainAction : .action)
            }
        }
        .padding(14)
    }

    // MARK: Try it

    private var tryIt: some View {
        VStack(spacing: 12) {
            if model.microphone != .granted {
                permission("mic", tr("Micrófono", "Microphone"), tr("Para oírte. Solo está abierto mientras dictas.", "To hear you. It is only open while you dictate."),
                           done: false, needed: true, button: model.microphone == .notAsked ? tr("Permitir", "Allow") : tr("Abrir Ajustes", "Open Settings"),
                           action: model.requestMicrophone)
                    .card()
            }
            HStack(spacing: 6) {
                Text(tr("Mantén", "Hold"))
                KeyCap(title: keyCap)
                Text(tr("y habla", "and speak"))
            }
            .font(.ui(.body, .medium))
            TextEditor(text: $sample)
                .font(.ui(.title))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($writing)
                .padding(10)
                .frame(height: 104)
                .card()
            if let obstacle {
                HStack(spacing: 6) {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                    Text(obstacle)
                }
                .font(.ui(.control))
                .foregroundStyle(Color.quiet)
            } else {
                Text(model.control == .allApps
                    ? tr("Dos toques seguidos dictan sin mantener la tecla. Esc cancela y ⌃⌘V vuelve a pegar lo último.",
                         "Tap twice to dictate without holding the key. Esc cancels, and ⌃⌘V pastes the last one again.")
                    : tr("En las demás apps, el texto queda copiado: pega con ⌘V. Dos toques seguidos dictan sin mantener la tecla y Esc cancela.",
                         "In other apps the text is left copied: paste with ⌘V. Tap twice to dictate without holding the key; Esc cancels."))
                    .font(.ui(.control))
                    .foregroundStyle(Color.quiet)
                    .multilineTextAlignment(.center)
            }
        }
        .onAppear { writing = true }
    }

    /// Why holding the key wouldn't write anything yet.
    private var obstacle: String? {
        if model.microphone != .granted { return tr("Falta el permiso del micrófono", "The microphone permission is missing") }
        switch model.status {
        case .ready: return nil
        case .downloading: return tr("En cuanto termine la descarga podrás probarlo", "You can try it as soon as the download is done")
        case .loading: return tr("Cargando el modelo…", "Loading the model…")
        case .noModel: return tr("Falta descargar un modelo", "There is no model yet")
        case let .failed(why): return why
        }
    }

    // MARK: Foot

    private var footer: some View {
        VStack(spacing: 12) {
            if model.status == .downloading, !alone {
                DownloadBar(title: tr("Descargando el modelo para dictar", "Downloading the model to dictate"), job: model.engineDownload) {
                    model.cancelDownload(Settings.missingModels)
                    step = .model
                }
                .frame(maxWidth: 520)
            } else if step == .model, case let .failed(why) = model.status {
                Text(why).font(.ui(.control)).foregroundStyle(.red).frame(maxWidth: 520)
            }
            if alone {
                Button(action: model.closePasteGuide) { Text(tr("Listo", "Done")).frame(minWidth: 96) }
                    .prominentGlassButton()
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            } else {
                navigation
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
    }

    private var navigation: some View {
        HStack {
            Button(step == .model ? tr("Ahora no", "Not now") : tr("Atrás", "Back")) {
                if let back = Step(rawValue: step.rawValue - 1) { step = back } else { model.finishWelcome() }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.quiet)
            Spacer()
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { each in
                    Circle().fill(Color.primary.opacity(each == step ? 0.6 : 0.17)).frame(width: 6, height: 6)
                }
            }
            .accessibilityHidden(true)
            Spacer()
            Button(action: advance) { Text(next).frame(minWidth: 96) }
                .prominentGlassButton()
                .controlSize(.large)
                // Return belongs to the box while trying it.
                .keyboardShortcut(step == .tryIt ? nil : .defaultAction)
        }
    }

    private var next: String {
        switch step {
        case .model: return model.isPreview && choice != .apple || !ModelCatalog.missing(for: choice, language: Settings.language).isEmpty && !isComing ? tr("Descargar", "Download") : tr("Continuar", "Continue")
        case .tryIt, .setUp: return tr("Continuar", "Continue")
        case .paste: return tr("Empezar", "Start")
        }
    }

    /// The chosen model is already on its way.
    private var isComing: Bool { model.status == .downloading && Settings.engine == choice }

    private func advance() {
        switch step {
        case .model:
            if !isComing { model.start(with: choice) }
            step = .tryIt
        case .tryIt: step = .setUp
        case .setUp:
            model.settle(opensAtLogin: opensAtLogin, extras: extras, of: offered)
            step = .paste
        case .paste: model.finishWelcome(sawPaste: true)
        }
    }
}
