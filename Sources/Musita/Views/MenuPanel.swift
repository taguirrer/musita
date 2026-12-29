import AppKit
import DictationCore
import Engines
import SwiftUI

/// What the menu bar icon opens: a row of glass buttons (meeting, chat, clipboard; the window at
/// the other end) over a sheet of text to type, paste or dictate into with the key. The
/// clipboard button turns the sheet into the clipboard history. The state is in the icon above,
/// so a line of text only shows when something is off.
struct MenuPanel: View {
    enum Content { case text, clipboard }

    @ObservedObject var model: AppModel
    var openWindow: () -> Void = {}
    /// Out of the way of the app the user goes on in.
    var dismissPanel: () -> Void = {}
    @State private var shown: Content
    /// The sheet was just copied: its button shows a tick for a moment.
    @State private var copiedSheet = false

    init(model: AppModel, openWindow: @escaping () -> Void = {}, dismissPanel: @escaping () -> Void = {}, showing: Content = .text) {
        self.model = model
        self.dismissPanel = dismissPanel
        self.openWindow = openWindow
        _shown = State(initialValue: showing)
    }
    @AppStorage(Settings.Key.hotkey) private var hotkey = Hotkey.rightCommand.rawValue
    @AppStorage(UILanguage.key) private var uiLanguage = UILanguage.system.rawValue

    /// Wide enough for four buttons, three of them with their names.
    static let size = NSSize(width: 384, height: 380)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            buttons
            if let notice { notice }
            if let started = model.meetingStartedAt { RecLabel(since: started) }
            UpdateNotice(updater: model.updater)
            switch shown {
            case .text: sheet
            case .clipboard: ClipList(model: model)
            }
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .overlay(alignment: .bottom) { VoiceCard(speaker: model.speaker).padding(10) }
        .font(.ui(.control))
        .id(uiLanguage)
    }

    // MARK: The buttons

    /// Every button by name; the window's goes without when there's no room for all of them.
    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            row(namesWindow: true)
            row(namesWindow: false)
        }
    }

    private func row(namesWindow: Bool) -> some View {
        HStack(spacing: 8) {
            GlassGroup {
                HStack(spacing: 8) {
                    GlassIconButton(symbol: model.meetingStartedAt == nil ? "record.circle" : "stop.fill",
                                    help: model.meetingStartedAt == nil ? tr("Grabar una reunión", "Record a meeting") : tr("Terminar la reunión", "End the meeting"),
                                    tint: model.meetingStartedAt == nil ? nil : .red,
                                    label: model.meetingStartedAt == nil ? tr("Reunión", "Meeting") : tr("Parar", "Stop"),
                                    pulsing: model.meetingStartedAt != nil) {
                        model.toggleMeeting()
                    }
                    .disabled(!model.isEnabled || (model.isRecording && model.meetingStartedAt == nil))
                    if model.canChat {
                        GlassIconButton(symbol: model.isChatting ? "stop.fill" : "bubble.left.and.bubble.right",
                                        help: model.isChatting ? tr("Terminar la charla", "End the chat") : tr("Hablar con Claude: di «enviar» y oye la respuesta", "Talk to Claude: say “send” and hear the answer"),
                                        tint: model.isChatting ? .accentColor : nil,
                                        label: model.isChatting ? tr("Parar", "Stop") : tr("Charla", "Chat"),
                                        pulsing: model.isChatting) {
                            model.toggleChat()
                            if model.isChatting { dismissPanel() }
                        }
                        .disabled(!model.isEnabled || model.isRecording || model.meetingStartedAt != nil)
                    }
                    GlassIconButton(symbol: "doc.on.clipboard",
                                    help: shown == .clipboard ? tr("Volver al texto", "Back to the text") : tr("Lo que has copiado", "What you have copied"),
                                    tint: shown == .clipboard ? .accentColor : nil,
                                    label: tr("Portapapeles", "Clipboard")) {
                        shown = shown == .clipboard ? .text : .clipboard
                    }
                }
            }
            Spacer(minLength: 0)
            GlassIconButton(symbol: "macwindow", help: tr("Abrir Musita", "Open Musita"),
                            label: namesWindow ? tr("Ventana", "Window") : nil, action: openWindow)
        }
    }

    /// One line, only when Musita can't take a dictation right now.
    private var notice: AnyView? {
        let line: (Color, String)
        if !model.isEnabled {
            // It is switched off in the right-click menu; the way back is where it is missed.
            return AnyView(HStack(spacing: 6) {
                Circle().fill(Color.quiet).frame(width: 6, height: 6)
                Text(tr("Apagado: no escucha la tecla ni el portapapeles", "Off: not listening to the key or the clipboard"))
                    .font(.ui(.small)).foregroundStyle(Color.quiet).lineLimit(2)
                Spacer(minLength: 6)
                Button(tr("Encender", "Switch on")) { model.setEnabled(true) }.buttonStyle(.mainAction)
            })
        } else {
            switch model.status {
            case .ready: return nil
            case .loading: line = (.orange, tr("Cargando el modelo…", "Loading the model…"))
            case .downloading:
                return AnyView(DownloadBar(title: tr("Descargando el modelo para dictar", "Downloading the model to dictate"),
                                           job: model.engineDownload) {
                    model.cancelDownload(Settings.missingModels)
                })
            case .noModel: line = (.orange, tr("Falta el modelo: descárgalo desde la ventana", "No model yet: download it from the window"))
            case let .failed(why): line = (.red, why)
            }
        }
        return AnyView(HStack(spacing: 6) {
            Circle().fill(line.0).frame(width: 6, height: 6)
            Text(line.1).font(.ui(.small)).foregroundStyle(Color.quiet).lineLimit(2)
        })
    }

    // MARK: The sheet

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.scratch)
                    .font(.ui(.body))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 7)
                if model.scratch.isEmpty {
                    Text(tr("Escribe, pega o mantén \(keyCap) y habla", "Type, paste, or hold \(keyCap) and speak"))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity)
            .card()
            if model.isRecording, !model.liveText.isEmpty { live }
            if !model.scratch.isEmpty {
                HStack(spacing: 10) {
                    Text(tr("\(count(model.scratch)) palabras", "\(count(model.scratch)) words")).font(.ui(.small)).foregroundStyle(Color.quiet).monospacedDigit()
                    Spacer()
                    SpeakButton(speaker: model.speaker, text: model.scratch)
                    RowButton(symbol: copiedSheet ? "checkmark" : "doc.on.doc", help: tr("Copiar", "Copy")) {
                        Paster.copy(model.scratch)
                        copiedSheet = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedSheet = false }
                    }
                    RowButton(symbol: "trash", help: tr("Vaciar", "Clear")) { model.clearScratch() }
                }
                .padding(.horizontal, 4)
            } else if let cleared = model.clearedScratch {
                // No question before clearing: it can be undone for as long as the sheet is empty.
                HStack(spacing: 10) {
                    Text(tr("Vaciado: \(count(cleared)) palabras", "Cleared: \(count(cleared)) words")).font(.ui(.small)).foregroundStyle(Color.quiet).monospacedDigit()
                    Spacer()
                    Button(tr("Deshacer", "Undo")) { model.restoreScratch() }.buttonStyle(.action)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    /// The words being said, as the preview hears them, until they land in the text.
    private var live: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(Color.red).frame(width: 5, height: 5)
            Text(model.liveText)
                .foregroundStyle(Color.quiet)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
    }

    private var keyCap: String { (Hotkey(rawValue: hotkey) ?? .rightCommand).keyCap }
    private func count(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// Reads the sheet aloud; whatever is being read, its controls are here.
private struct SpeakButton: View {
    @ObservedObject var speaker: Speaker
    let text: String

    var body: some View {
        SpeakControl(speaker: speaker, text: text, active: speaker.isBusy, size: 22)
            .disabled(!speaker.isBusy && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

/// The speaker: a round button (its circle shows on hover); pressed, a spinner while the voice
/// gets ready, and then it opens into two, pause or play and a square stop.
struct SpeakControl: View {
    @ObservedObject var speaker: Speaker
    let text: String
    /// Whether what `speaker` reads is this control's.
    let active: Bool
    /// The circle's diameter.
    var size: CGFloat = 22
    @Environment(\.isEnabled) private var isEnabled

    private enum Face: Equatable { case speaker, waiting, playing }

    private var face: Face {
        guard active else { return .speaker }
        return speaker.state == .speaking ? .playing : .waiting
    }

    var body: some View {
        Group {
            switch face {
            case .speaker:
                RoundIcon(symbol: "speaker.wave.2", help: tr("Leer en voz alta", "Read aloud"), size: size) { speaker.toggle(text) }
            case .waiting:
                ProgressView().controlSize(.mini).frame(width: size, height: size)
                    .help(tr("Preparando la voz…", "Getting the voice ready…"))
            case .playing:
                HStack(spacing: 1) {
                    RoundIcon(symbol: speaker.isPaused ? "play.fill" : "pause.fill",
                              help: speaker.isPaused ? tr("Seguir", "Resume") : tr("Pausa", "Pause"),
                              size: size, tint: .accentColor) { speaker.togglePause() }
                    RoundIcon(symbol: "stop.fill", help: tr("Parar", "Stop"), size: size, tint: .accentColor) { speaker.stop() }
                }
                .padding(1)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .transition(.scale(scale: 0.4, anchor: .leading).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.75), value: face)
        .opacity(isEnabled ? 1 : 0.35)
    }
}

/// An icon in a circle that shows on hover.
struct RoundIcon: View {
    let symbol: String
    let help: String
    var size: CGFloat = 22
    var tint: Color? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.5, weight: .medium))
                .foregroundStyle(tint ?? (hovering ? Color.primary : Color.quiet))
                .frame(width: size, height: size)
                .background(Circle().fill((tint ?? .primary).opacity(hovering && isEnabled ? 0.16 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The popup over the panel when a text couldn't be read, and why.
struct VoiceCard: View {
    @ObservedObject var speaker: Speaker

    var body: some View {
        if case let .failed(why) = speaker.state { failed(why) }
    }

    private func failed(_ why: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.ui(.body))
                Text(tr("No se pudo leer en voz alta", "Couldn't read it aloud")).font(.ui(.body, .semibold))
            }
            Text(why).font(.ui(.small)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(tr("Cerrar", "Close")) { speaker.dismiss() }.buttonStyle(.action)
                Button(tr("Reintentar", "Try again")) { speaker.retry() }.buttonStyle(.action)
            }
        }
        .padding(12)
        .cardOnTop()
    }
}

private extension View {
    /// A card that floats over the panel.
    func cardOnTop() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.floating, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.floating, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

/// That a meeting is being recorded, and for how long.
struct RecLabel: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 6) {
                Circle().fill(Color.red).frame(width: 6, height: 6)
                Text(tr("Grabando la reunión · ", "Recording the meeting · ") + Self.elapsed(context.date.timeIntervalSince(since)))
                    .font(.ui(.small))
                    .monospacedDigit()
                    .foregroundStyle(Color.quiet)
            }
        }
    }

    /// "4:07", "1:02:45".
    static func elapsed(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        let hours = whole / 3600, minutes = whole / 60 % 60, rest = whole % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

/// The clipboard history: a click puts one back on the clipboard.
private struct ClipList: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if model.clips.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard").font(.ui(.heading)).foregroundStyle(.tertiary)
                    Text(Settings.clipboardHistory
                         ? tr("Lo que copies aparecerá aquí", "What you copy will show up here")
                         : tr("El historial del portapapeles está desactivado en Ajustes", "Clipboard history is off in Settings"))
                        .foregroundStyle(Color.quiet)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.clips) { clip in
                            ClipRow(clip: clip, image: model.image(clip), speaker: model.speaker, copy: { model.copy(clip) }, remove: { model.remove(clip) })
                            if clip.id != model.clips.last?.id { Hairline(inset: 40) }
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .card()
    }
}

/// One thing copied: its kind (or the image itself) on the left, what it was, and when.
struct ClipRow: View {
    let clip: ClipItem
    let image: ClipPNG?
    var speaker: Speaker? = nil
    let copy: () -> Void
    let remove: () -> Void
    var compact = true
    @State private var copied = false

    var body: some View {
        HoverRow { hovering in
            HStack(alignment: .center, spacing: 10) {
                ClipIcon(clip: clip, image: image)
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.kind == .text ? clip.text : clip.summary)
                        .lineLimit(compact ? 2 : 6)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                    Text([clip.date.formatted(date: .omitted, time: .shortened), clip.app].compactMap { $0 }.joined(separator: " · "))
                        .font(.ui(.small))
                        .foregroundStyle(Color.quiet)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if let speaker, clip.kind == .text { RowSpeakButton(speaker: speaker, text: clip.text, hovering: hovering) }
                    HStack(spacing: 6) {
                        RowButton(symbol: copied ? "checkmark" : "doc.on.doc", help: tr("Copiar", "Copy")) { act() }
                        RowButton(symbol: "trash", help: tr("Borrar", "Delete"), action: remove)
                    }
                    .opacity(hovering || copied ? 1 : 0)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(hovering ? 0.035 : 0))
            .contentShape(Rectangle())
            .onTapGesture { act() }
            .help(clip.kind == .files ? clip.text : tr("Clic para copiarlo otra vez", "Click to copy it again"))
        }
    }

    private func act() {
        copy()
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

/// A copy's speaker: reads it aloud, and while it does, stays in sight with its pause and stop.
struct RowSpeakButton: View {
    @ObservedObject var speaker: Speaker
    let text: String
    let hovering: Bool

    var body: some View {
        let mine = speaker.isReading(text)
        SpeakControl(speaker: speaker, text: text, active: mine, size: 20)
            .opacity(hovering || mine ? 1 : 0)
    }
}

/// The image itself, small; or the kind of thing copied.
struct ClipIcon: View {
    let clip: ClipItem
    let image: ClipPNG?

    var body: some View {
        Group {
            if clip.kind == .image, let image {
                ClipPicture(png: image, side: 44, mode: .fill) { symbol }
            } else {
                symbol
            }
        }
        .frame(width: 22, height: 22)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
    }

    private var symbol: some View {
        Image(systemName: clip.kind == .image ? "photo" : clip.kind == .files ? "doc" : "doc.on.clipboard")
            .font(.ui(.small, .medium))
            .foregroundStyle(Color.quiet)
    }
}

/// A line under the buttons while a new version is on its way, so the app closing to install
/// it is never a surprise. Nothing at all otherwise.
private struct UpdateNotice: View {
    @ObservedObject var updater: Updater

    var body: some View {
        if let notice = updater.notice {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.ui(.small, .semibold)).foregroundStyle(.orange)
                Text(notice).lineLimit(2)
            }
            .font(.ui(.small))
            .foregroundStyle(Color.quiet)
        }
    }
}
