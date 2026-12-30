import AppKit
import SwiftUI
import AVFoundation
import DictationCore
import Engines

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var controller: DictationController!
    private var model: AppModel!
    private var updater: Updater!
    private var window: MainWindow!
    private var popover: NSPopover!
    private var news: NewsWindow!
    /// SIGTERM, as the installer sends it: quit as from the menu, not on the spot.
    private var termination: DispatchSourceSignal?
    private var isQuitting = false
    /// Where AI assistants ask for things, if the user lets them.
    private var assistants: AssistantDesk!
    /// Sent by a second copy of the app before it leaves: see `InstanceLock`.
    private static let showWindow = Notification.Name("io.github.taguirrer.musita.show-window")
    /// The right-click menu: the window, Settings, the news, the off switch and Quit.
    private let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: EngineLocator.modelsFolder, withIntermediateDirectories: true)
        NSApp.mainMenu = mainMenu()
        // The menu bar is built once; build it again when the app's language changes.
        var language = UILanguage.current
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.assistants?.follow()
            guard let self, UILanguage.current != language else { return }
            language = UILanguage.current
            NSApp.mainMenu = self.mainMenu()
        }

        try? FileManager.default.removeItem(at: Settings.finishingURL)
        backUpBeforeNewVersion()
        controller = DictationController(history: HistoryStore(url: Settings.historyURL, retention: Settings.historyRetention),
                                         learned: LearnedStore(url: Settings.learnedURL),
                                         performance: PerformanceLog(url: Settings.performanceURL),
                                         clipboard: ClipboardStore(url: Settings.clipboardURL, folder: Settings.clipboardFolder,
                                                                   retention: Settings.historyRetention))
        updater = Updater(controller: controller)
        model = AppModel(controller: controller, updater: updater)
        model.welcomeIfNew()
        // An update closed the app with the window open: it opens again where it was.
        let reopen = Settings.reopenAfterUpdate.map(WindowPlace.init(saved:))
        Settings.reopenAfterUpdate = nil
        window = MainWindow(model: model, pane: reopen?.pane ?? .home, settingsTab: reopen?.tab ?? .general)
        updater.onPhase = { [weak self] in self?.refreshIcon() }
        updater.onInstalling = { [weak self] in
            guard let self, self.window.isVisible else { return }
            Settings.reopenAfterUpdate = WindowPlace(pane: self.model.shownPane, tab: self.model.shownTab).saved
        }
        quitOnTerminationSignal()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(openWindow), name: Self.showWindow,
                                                            object: nil, suspensionBehavior: .deliverImmediately)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        // A click opens the panel; a right click (or ⌃ click), the menu.
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = MenuPanel.size
        popover.contentViewController = NSHostingController(rootView: MenuPanel(model: model, openWindow: { [weak self] in
            self?.popover.performClose(nil)
            self?.window.show()
        }, dismissPanel: { [weak self] in self?.popover.performClose(nil) }))
        // Laid out ahead of the first click, which would otherwise wait for it.
        DispatchQueue.main.async { [popover] in
            guard let view = popover?.contentViewController?.view else { return }
            view.frame = NSRect(origin: .zero, size: MenuPanel.size)
            view.layoutSubtreeIfNeeded()
        }

        news = NewsWindow { [weak self] in self?.perform($0) }

        controller.onCheckInput = { [weak self] in
            guard let self else { return }
            self.model.openSettings(.voice)
            self.window.show()
        }
        controller.onChange = { [weak self] in
            self?.refreshIcon()
            self?.model.refresh()
        }
        refreshIcon()
        Log.write("launched")
        // The guide says what each permission is for before macOS asks.
        if !model.showsWelcome {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                if !granted { Log.error("microphone: access denied") }
            }
        }
        controller.start()
        model.resumeExtras()
        updater.start()
        assistants = AssistantDesk(model: model) { [weak self] in self?.window.show() }

        // Until there is a model and a microphone there is nothing to dictate with: show how to
        // finish. And say so if Musita used to paste and is no longer allowed to.
        if model.needsSetup || !controller.hotkeyActive || model.lostControl() || reopen != nil {
            window.show()
        } else {
            showNewsIfAny()
        }
    }

    /// The first time a version runs, before it touches the user's files, they are copied. The
    /// recordings kept for training aren't: they are meant to last as little as possible.
    private func backUpBeforeNewVersion() {
        guard let commit = Updater.commit, commit != Settings.lastRunCommit else { return }
        do {
            try Backups(beside: Settings.historyURL)
                .save([Settings.historyURL, Settings.dictionaryURL, Settings.learnedURL, Settings.snippetsURL], as: .update)
            Settings.lastRunCommit = commit
            Log.write("backup: copied the history, the dictionary and the learned words")
        } catch {
            Log.error("backup: \(error.localizedDescription)")
        }
    }

    /// The installer closes the app with SIGTERM, which would end it on the spot. Handled, it
    /// quits as from the menu: what was being watched is learned and saved first. A dictation
    /// under way is finished and pasted before that.
    private func quitOnTerminationSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, !self.isQuitting else { return }
            self.isQuitting = true
            // It has no end of its own to wait for.
            if self.controller.isChatting { self.controller.toggleChat() }
            Log.write("quitting: asked to by the system or the installer" + (self.controller.isBusy ? ", once the dictation is done" : ""))
            self.quitWhenFree()
        }
        source.resume()
        termination = source
    }

    private func quitWhenFree() {
        guard controller.isBusy else { return NSApp.terminate(nil) }
        // Written again each time: its date says the app is alive and only waiting.
        try? Data().write(to: Settings.finishingURL)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.quitWhenFree() }
    }

    /// After an update, what it brings, as a tutorial, once. Someone who has never dictated
    /// gets none of it: everything is new to them, and the setup shows the way.
    private func showNewsIfAny() {
        let all = NewsCatalog.all
        let unseen = News.unseen(all, seen: Settings.newsSeen, newUser: controller.history.items.isEmpty)
        Settings.newsSeen.formUnion(all.map(\.id))
        guard !unseen.isEmpty else { return }
        Log.write("news: showing \(unseen.map(\.id).joined(separator: ", "))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.news.show(unseen) }
    }

    /// What a page of the news opens with "Try it".
    private func perform(_ action: NewsAction) {
        switch action {
        case .openPanel: showPanel()
        case .openHistory:
            model.openHome()
            window.show()
        case .openVoiceSettings:
            model.openSettings(.voice)
            window.show()
        case .openStyleSettings:
            model.openSettings(.style)
            window.show()
        case .openLearningSettings:
            model.openSettings(.learning)
            window.show()
        case .openPrivacySettings:
            model.openSettings(.privacy)
            window.show()
        }
    }

    /// Opening the app again (Finder, Spotlight) brings the window up.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.show()
        return false
    }

    static func askRunningCopyToShow() {
        DistributedNotificationCenter.default().postNotificationName(showWindow, object: nil, userInfo: nil, deliverImmediately: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        let released = controller.quit()
        try? FileManager.default.removeItem(at: Settings.finishingURL)
        guard !released else { return }
        // A model is still loading or transcribing, and can't be freed under it. `exit` would
        // run ggml's clean-up, which aborts when it finds a model on the GPU: end without it.
        // Everything is saved by now, and the system takes the memory back.
        Log.write("quitting: without waiting for a model still in use")
        Log.flush()
        UserDefaults.standard.synchronize()
        _exit(0)
    }

    @objc private func statusClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.performClose(nil)
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        guard !popover.isShown, let button = statusItem.button else { return }
        // Active, so the panel's text takes typing and ⌘V.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    // MARK: Menus

    /// Seen only while the window is open (see `MainWindow.show`), but it is also what makes
    /// ⌘C, ⌘V, ⌘W, ⌘, and ⌘Q work in the panel and the news.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let menu = NSMenu(title: title)
            for (name, action, key) in items { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            parent.submenu = menu
            main.addItem(parent)
        }
        add("Musita", [(tr("Ajustes…", "Settings…"), #selector(openSettings), ","),
                        (tr("Salir de Musita", "Quit Musita"), #selector(NSApplication.terminate(_:)), "q")])
        add(tr("Edición", "Edit"), [
            (tr("Deshacer", "Undo"), Selector(("undo:")), "z"), (tr("Rehacer", "Redo"), Selector(("redo:")), "Z"),
            (tr("Cortar", "Cut"), #selector(NSText.cut(_:)), "x"), (tr("Copiar", "Copy"), #selector(NSText.copy(_:)), "c"),
            (tr("Pegar", "Paste"), #selector(NSText.paste(_:)), "v"), (tr("Seleccionar todo", "Select All"), #selector(NSText.selectAll(_:)), "a"),
        ])
        add(tr("Ventana", "Window"), [
            (tr("Cerrar", "Close"), #selector(NSWindow.performClose(_:)), "w"),
            (tr("Minimizar", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }

    /// The right-click menu holds only what the panel doesn't: the state in words, the window,
    /// Settings, the news, the off switch and Quit. Meetings and the clipboard are in the panel;
    /// ⌃⌘V pastes the last dictation from anywhere.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for line in stateLines {
            let state = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            state.isEnabled = false
            menu.addItem(state)
        }
        menu.addItem(.separator())
        menu.addItem(item(tr("Abrir Musita…", "Open Musita…"), #selector(openWindow)))
        menu.addItem(item(tr("Ajustes…", "Settings…"), #selector(openSettings), key: ","))
        menu.addItem(item(tr("Novedades…", "What's New…"), #selector(showNews)))
        menu.addItem(.separator())
        menu.addItem(item(controller.isEnabled ? tr("Apagar Musita", "Switch Musita Off") : tr("Encender Musita", "Switch Musita On"),
                          #selector(toggleEnabled)))
        menu.addItem(item(tr("Salir de Musita", "Quit Musita"), #selector(quit), key: "q"))
    }

    /// What Musita is doing, and what the updater has to say if anything.
    private var stateLines: [String] { [statusText(), updater?.notice].compactMap { $0 } }

    private func statusText() -> String {
        if !controller.isEnabled { return tr("Apagado", "Off") }
        if controller.isInMeeting { return tr("Grabando una reunión", "Recording a meeting") }
        if controller.isChatting { return tr("En una charla con Claude", "Chatting with Claude") }
        switch controller.status {
        case .loading: return tr("Cargando el modelo…", "Loading the model…")
        case .downloading: return tr("Descargando el modelo…", "Downloading the model…")
        case .noModel: return tr("Falta el modelo: ábreme para descargarlo", "No model yet: open me to download it")
        case let .failed(why): return tr("Error: \(why)", "Error: \(why)")
        case let .ready(engine):
            return controller.hotkeyActive
                ? tr("\(engine) · mantén \(Settings.hotkey.title) para dictar", "\(engine) · hold \(Settings.hotkey.title) to dictate")
                : tr("\(engine) · macOS no deja usar \(Settings.hotkey.title): elige otra tecla en Ajustes", "\(engine) · macOS won't let \(Settings.hotkey.title) be used: choose another key in Settings")
        }
    }

    private func refreshIcon() {
        let state: StatusIcon.State
        switch controller.status {
        case _ where !controller.isEnabled: state = .off
        case _ where controller.isInMeeting: state = .meeting
        case .loading, .downloading: state = .loading
        case .failed, .noModel: state = .failed
        case .ready: state = controller.isRecording || controller.isChatting ? .listening : .ready
        }
        statusItem.button?.image = StatusIcon.image(state, badge: updater?.isUpdating ?? false)
        // Not a tooltip: when macOS misses the pointer leaving the icon, one stays up for good, and
        // each time it is set (every dictation) it moves next to the pointer, over other apps.
        statusItem.button?.setAccessibilityHelp(stateLines.joined(separator: "\n"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    // MARK: Actions

    @objc private func toggleEnabled() {
        model.setEnabled(!controller.isEnabled)
    }

    @objc private func openWindow() {
        window.show()
    }

    @objc private func openSettings() {
        model.openSettings(.general)
        window.show()
    }

    /// The latest release's news, again.
    @objc private func showNews() {
        news.show(Array(NewsCatalog.all.prefix(1)))
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
