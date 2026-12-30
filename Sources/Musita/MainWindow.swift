import AppKit
import DictationCore
import Engines
import SwiftUI

/// The app's one window. Musita lives in the menu bar; the window comes and goes, and while it
/// is open Musita is an app like the rest, with its menus at the top and its icon in the Dock.
final class MainWindow: NSObject, NSWindowDelegate {
    /// Wide enough for the full layout; made narrower than `RootView.wideFrom`, the window
    /// folds into a strip of icons and plain rows.
    static let size = NSSize(width: 860, height: 540)
    static let compactSize = NSSize(width: 380, height: 250)

    private let model: AppModel
    private let pane: Pane
    private let settingsTab: SettingsView.Tab
    private var window: NSWindow?

    init(model: AppModel, pane: Pane = .home, settingsTab: SettingsView.Tab = .general) {
        self.model = model
        self.pane = pane
        self.settingsTab = settingsTab
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Musita"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.contentMinSize = NSSize(width: 320, height: 220)
            // The whole window is a sheet of glass; the panes sit on it.
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView = Self.onGlass(NSHostingView(rootView: RootView(model: model, pane: pane, settingsTab: settingsTab)))
            // On glass the window works out Tab's order only once: rows added later would be left out.
            window.autorecalculatesKeyViewLoop = true
            window.center()
            window.setFrameAutosaveName("Small")
            window.delegate = self
            self.window = window
        }
        model.startPolling()
        guard NSApp.isActive, NSApp.activationPolicy() != .regular else { return bringForward() }
        // Already active, from the panel or the news, macOS would leave the previous app's menus
        // at the top: it only changes them when another app becomes active. So step back first.
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.bringForward()
        }
    }

    private func bringForward() {
        NSApp.setActivationPolicy(.regular)
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Liquid Glass where the system has it, the older blur where it doesn't.
    static func onGlass(_ content: NSView, size: NSSize = MainWindow.size) -> NSView {
        let frame = NSRect(origin: .zero, size: size)
        content.frame = frame
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.contentView = content
            return glass
        }
        let blur = NSVisualEffectView(frame: frame)
        blur.material = .underWindowBackground
        blur.blendingMode = .behindWindow
        blur.state = .active
        content.autoresizingMask = [.width, .height]
        blur.addSubview(content)
        return blur
    }

    func windowWillClose(_ notification: Notification) {
        model.stopPolling()
        NSApp.setActivationPolicy(.accessory)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.loadLists()  // the dictionary may have been edited by hand meanwhile
    }
}

/// A window that stays where it is put: macOS moves one with a title bar back onto the screen
/// when it is shown, and `Snapshot` would flash every pane in front of the user.
private final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Draws the window's panes to PNG files with sample data, for documentation and for checking
/// the layout without clicking through the app: `Musita --snapshot <folder>`.
enum Snapshot {
    static func render(to folder: URL) {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ready = AppModel.preview(), fresh = AppModel.preview(setUp: false)
        var shots: [(String, AppModel, Pane?, SettingsView.Tab, NSSize)] = [
            ("home", ready, .home, .general, MainWindow.size), ("setup", fresh, .home, .general, MainWindow.size),
            ("dictionary", ready, .dictionary, .general, MainWindow.size), ("snippets", ready, .snippets, .general, MainWindow.size),
            ("home-compact", ready, .home, .general, MainWindow.compactSize),
            ("settings-compact", ready, .settings, .general, MainWindow.compactSize),
        ]
        shots += SettingsView.Tab.allCases.map { ("settings-\($0.rawValue)", ready, .settings, $0, MainWindow.size) }
        // A word being practised: reading, after a mistake, at the end, and with nothing to train.
        for (name, step) in [("recording", PracticeSession.Step.recording), ("again", .ready(tr("No parece la frase de arriba. Léela otra vez.", "That doesn't sound like the sentence above. Read it again."))),
                             ("done", .done), ("off", .ready("off"))] {
            shots.append(("dictionary-practice-\(name)", AppModel.preview(practising: step), .dictionary, .general, MainWindow.size))
        }
        shots.append(("dictionary-practice-compact", AppModel.preview(practising: .recording), .dictionary, .general, MainWindow.compactSize))
        // The menu bar panel (pane nil): its text, its clipboard list, and in a meeting.
        let meeting = AppModel.preview(meeting: true)
        // And with a new version ready to install.
        let updating = AppModel.preview()
        updating.updater.pretend(.waiting)
        let engineComing = AppModel.preview(downloading: ModelCatalog.turbo), wordsComing = AppModel.preview(downloading: ModelCatalog.preview)
        shots += [("setup-downloading", engineComing, .home, .general, MainWindow.size),
                  ("settings-voice-downloading", wordsComing, .settings, .voice, MainWindow.size),
                  ("panel-downloading", engineComing, nil, .general, MenuPanel.size)]
        shots += [("panel", ready, nil, .general, MenuPanel.size), ("panel-clipboard", ready, nil, .privacy, MenuPanel.size),
                  ("panel-meeting", meeting, nil, .general, MenuPanel.size), ("panel-updating", updating, nil, .general, MenuPanel.size),
                  ("panel-voice-failed", AppModel.preview(voice: .failed(tr("La voz de macOS no responde; vuelve a probar", "The macOS voice isn't answering; try again"))),
                   nil, .general, MenuPanel.size),
                  ("panel-reading", AppModel.preview(voice: .speaking), nil, .general, MenuPanel.size)]
        var views: [(String, AnyView, NSSize)] = shots.map { name, model, pane, tab, size in
            let view: AnyView = pane.map { AnyView(RootView(model: model, pane: $0, settingsTab: tab)) }
                ?? AnyView(MenuPanel(model: model, showing: tab == .privacy ? .clipboard : .text).ignoresSafeArea())
            return (name, view, size)
        }
        // The first-run guide, step by step.
        let byHand = AppModel.preview(control: .none), someApps = AppModel.preview(control: .someApps)
        for (name, step, model) in [("welcome-model", WelcomeView.Step.model, fresh), ("welcome-try-microphone", .tryIt, fresh),
                                    ("welcome-try-downloading", .tryIt, engineComing), ("welcome-try", .tryIt, byHand),
                                    ("welcome-set-up", .setUp, byHand),
                                    ("welcome-paste", .paste, byHand), ("welcome-paste-some-apps", .paste, someApps),
                                    ("welcome-paste-done", .paste, ready)] {
            views.append((name, AnyView(WelcomeView(model: model, step: step).ignoresSafeArea()), MainWindow.size))
        }
        views.append(("welcome-compact", AnyView(WelcomeView(model: fresh).ignoresSafeArea()), MainWindow.compactSize))
        for (name, pane) in [("home-by-hand", Pane.home), ("settings-by-hand", .settings)] {
            views.append((name, AnyView(RootView(model: byHand, pane: pane)), MainWindow.size))
        }
        views.append(("home-by-hand-compact", AnyView(RootView(model: byHand)), MainWindow.compactSize))
        // The menu bar icon, large, with and without the dot of a new version.
        views.append(("icon", AnyView(HStack(spacing: 24) {
            ForEach([false, true], id: \.self) { badge in
                Image(nsImage: StatusIcon.image(.ready, badge: badge)).resizable().interpolation(.high)
                    .frame(width: 100, height: 52)
            }
        }.padding(20)), NSSize(width: 268, height: 92)))
        // The news, as after an update.
        views.append(("news", AnyView(NewsView(pages: News.pages(Array(NewsCatalog.all.prefix(1))))), NewsView.size))
        for (name, view, size) in views {
            let frame = NSRect(origin: .zero, size: size)
            let host = NSHostingView(rootView: view)
            host.frame = frame
            let window = OffscreenWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView],
                                         backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))  // drawn, but never on screen
            window.orderFrontRegardless()
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            // SwiftUI draws most of the window in layers, which only a layer render picks up.
            let scale = 2
            if let layer = host.layer,
               let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(frame.width) * scale,
                                             pixelsHigh: Int(frame.height) * scale, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
               let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
                context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                if layer.isGeometryFlipped {
                    context.translateBy(x: 0, y: frame.height)
                    context.scaleBy(x: 1, y: -1)
                }
                // The layers sit on the window's own background, which they don't include.
                host.effectiveAppearance.performAsCurrentDrawingAppearance {
                    context.setFillColor(NSColor.windowBackgroundColor.cgColor)
                }
                context.fill(frame)
                layer.render(in: context)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("\(name).png"))
            }
            window.orderOut(nil)
        }
    }
}

/// Puts the window or the pill on screen for a few seconds with sample data, to look at the
/// glass (which `Snapshot` can't draw) without dictating: `Musita --demo window` (or
/// `window:settings:voice` for a pane and a Settings tab), `--demo panel` (or `panel:meeting`),
/// `--demo news`, `--demo call` (or `call:end`), or `--demo pill:<state>` with idle, recording, handsfree, busy, offer, alert, choice, choice-long or a message to show.
/// `pill:words` is recording with the last words heard, and `pill:tour` goes through them all.
/// `--look` tries out another pill (see `PillLook`), and `--seconds` says how long it stays.
private struct DemoDownload: View {
    @ObservedObject var downloads: ModelDownloads
    let model: DownloadableModel

    var body: some View {
        DownloadBar(title: "Whisper \(model.title)", job: downloads.job(model)) { downloads.cancel([model]) }
            .onReceive(downloads.$jobs) { jobs in if let job = jobs[model.file] { print(job.line) } }
    }
}

enum Demo {
    static func run(_ what: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var keep: [Any] = []
        let arguments = CommandLine.arguments
        var seconds = arguments.firstIndex(of: "--seconds").flatMap { $0 + 1 < arguments.count ? Double(arguments[$0 + 1]) : nil }
        if what.hasPrefix("panel") {
            // "panel", "panel:meeting": the menu bar panel, in a window of its own.
            let model = AppModel.preview(meeting: what.hasSuffix("meeting"))
            let window = NSPanel(contentRect: NSRect(origin: .zero, size: MenuPanel.size), styleMask: [.titled, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            // The title bar isn't there in the real one, nor should its room be here.
            let view = NSHostingView(rootView: MenuPanel(model: model).ignoresSafeArea())
            view.sizingOptions = []
            window.contentView = MainWindow.onGlass(view, size: MenuPanel.size)
            window.setFrame(NSRect(origin: .zero, size: MenuPanel.size), display: false)
            window.center()
            window.orderFrontRegardless()
            keep += [model, window]
        } else if what.hasPrefix("download:") {
            // "download:ggml-base.bin": fetches that catalog model for real, with its bar on
            // screen. Point MUSITA_MODELS at a scratch folder first.
            guard let file = what.split(separator: ":").last.map(String.init), let model = ModelCatalog.model(file: file) else { exit(2) }
            let downloads = ModelDownloads()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: DemoDownload(downloads: downloads, model: model).padding(14))
            window.center()
            window.orderFrontRegardless()
            keep += [downloads, window]
            downloads.fetch([model]) { failure in
                print(failure.map { "failed: \($0.message)" } ?? "done: \(ModelCatalog.isInstalled(model))")
                exit(failure == nil ? 0 : 1)
            }
            withExtendedLifetime(keep) { app.run() }
        } else if what == "news" {
            let news = NewsWindow { print($0) }
            news.show(Array(NewsCatalog.all.prefix(1)))
            keep.append(news)
        } else if what.hasPrefix("call") {
            // "call", "call:end": what is said when a call starts and ends.
            let banner = CallBanner(), app = "/System/Applications/FaceTime.app"
            if what.hasSuffix("end") {
                banner.show(tr("Llamada terminada", "Call over"), tr("Dejo de grabar en 8 segundos", "Recording stops in 8 seconds"),
                            app: app, action: tr("Seguir", "Keep going"), countdown: 8) { print("keep going") }
            } else {
                banner.show(tr("Llamada en FaceTime", "Call in FaceTime"), tr("Empiezo a transcribir en 8 segundos", "Transcribing starts in 8 seconds"),
                            app: app, action: tr("Empezar ya", "Start now"), countdown: 8,
                            refusal: tr("Cancelar", "Cancel"), dismiss: { print("cancelled") }) { print("start now") }
            }
            keep.append(banner)
        } else if what.hasPrefix("window") {
            // "window", "window:dictionary", "window:settings:voice"
            let parts = what.split(separator: ":").map(String.init)
            let window = MainWindow(model: AppModel.preview(),
                                    pane: parts.count > 1 ? Pane(rawValue: parts[1]) ?? .home : .home,
                                    settingsTab: parts.count > 2 ? SettingsView.Tab(rawValue: parts[2]) ?? .general : .general)
            window.show()
            keep.append(window)
        } else {
            let hud = HUD()
            keep.append(hud)
            let state = what.replacingOccurrences(of: "pill:", with: "")
            if state == "tour" {
                // As they follow each other in real use; the numbers are when each one starts.
                let steps: [(Double, String)] = [(0, "idle"), (2, "words"), (8, "busy"), (13, "idle"), (14, "handsfree"), (18, "busy"),
                                                 (19, "choice"), (24, "offer"), (30, "alert"), (34, tr("Copiado: pega con ⌘V", "Copied — paste with ⌘V")), (37, "idle")]
                // A click takes over: it starts and stops dictating, as in the app.
                var isTouched = false
                for (start, state) in steps {
                    DispatchQueue.main.asyncAfter(deadline: .now() + start) { if !isTouched { show(state, on: hud) } }
                }
                hud.onClick = {
                    isTouched = true
                    let wasDictating = voice?.isValid == true
                    show(wasDictating ? "busy" : "handsfree", on: hud)
                    guard wasDictating else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if voice?.isValid != true { show("idle", on: hud) } }
                }
                hud.onCancel = {
                    isTouched = true
                    show("idle", on: hud)
                }
                seconds = seconds ?? 39
            } else {
                show(state, on: hud)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (seconds ?? 8)) { exit(0) }
        withExtendedLifetime(keep) { app.run() }
        exit(0)
    }

    private static var voice: Timer?

    /// Puts the pill in one of its states, as if dictating.
    private static func show(_ state: String, on hud: HUD) {
        voice?.invalidate()
        hud.caption(nil)
        switch state {
        case "idle": hud.showIdle()
        case "recording", "handsfree", "words":
            hud.showRecording(handsFree: state == "handsfree")
            let words = tr("pues lo miro con calma esta tarde y te digo algo antes de las seis", "well let me look at it this afternoon and I'll tell you before six")
                .split(separator: " ")
            var step = 0.0
            voice = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                step += 1
                hud.level(Float(0.004 + 0.09 * abs(sin(step / 3)) * abs(sin(step / 11))))
                let said = Int(step / 8)
                if state == "words", step.truncatingRemainder(dividingBy: 8) == 0, said <= words.count {
                    hud.caption(words.prefix(said).suffix(5).joined(separator: " "))
                }
            }
        case "busy": hud.showTranscribing(audioSeconds: 84)
        case "alert": hud.alert(tr("No llega audio de «Interfaz de audio USB»", "No audio from “USB audio interface”"),
                                action: tr("Revisar entrada", "Check input"), seconds: 60) { print("check input") }
        case "offer": hud.offer(tr("Anotado para entrenar: Matías → Mathieu", "Noted for training: Matías → Mathieu"), seconds: 6) { print("undone") }
        case "choice":
            hud.choose("Le envío el enlace del documento; le ruego que lo revise cuando pueda y me indique su parecer.",
                       hint: tr("↩ Muy formal  ·  esc Original  ·  otra tecla: no pegar", "↩ Very formal  ·  esc Original  ·  any other key: don't paste")) { print("picked") }
        case "choice-long":
            hud.choose(String(repeating: "Le confirmo que mañana a las 10:30 procederemos a la recogida de las 12 bicicletas en su oficina de Barcelona. ", count: 5),
                       hint: tr("↩ Muy formal  ·  esc Original  ·  otra tecla: no pegar", "↩ Very formal  ·  esc Original  ·  any other key: don't paste")) { print("picked") }
        case let message: hud.flash(message, seconds: 60)
        }
    }
}
