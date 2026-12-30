import AppKit
import DictationCore
import Engines

/// Whether the app is where it can stay. Opened straight from the installer, or from Downloads
/// (macOS then runs it from a hidden read-only copy), it works until that disk goes: the login
/// item, the assistants' server and the permissions would point to a place that isn't there.
enum Installation {
    private static let adoptedKey = "adoptedFormerName"

    /// Takes over what the app had as Susurro, the first time it opens with its new name. Before
    /// anything reads a file or a setting. The permissions can't be taken over: macOS asks again.
    static func adoptFormerName() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: adoptedKey), let id = Bundle.main.bundleIdentifier else { return }
        let new = EngineLocator.supportFolder
        let old = new.deletingLastPathComponent().appendingPathComponent("Susurro")
        do {
            if try FormerName.moveFolder(from: old, to: new) { Log.write("former name: the folder is now \(new.path)") }
        } catch {
            // Tried again the next time it opens, before there is a new folder in the way.
            Log.error("former name: can't move \(old.path): \(error.localizedDescription)")
            return
        }
        if let settings = defaults.persistentDomain(forName: FormerName.bundleID) {
            FormerName.copySettings(settings, to: defaults, domain: id)
            Log.write("former name: took over \(settings.count) settings")
        }
        Assistant.adoptFormerName()
        defaults.set(true, forKey: adoptedKey)
    }

    /// Says to move the app to Applications, and quits, if it runs from a read-only disk.
    static func quitUnlessInstalled() {
        let disk = try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        guard Bundle.main.bundleURL.pathExtension == "app", disk?.volumeIsReadOnly == true else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = tr("Mueve Musita a Aplicaciones", "Move Musita to Applications")
        alert.informativeText = tr("Arrastra Musita a la carpeta Aplicaciones y ábrela desde ahí.",
                                   "Drag Musita to the Applications folder and open it from there.")
        alert.addButton(withTitle: tr("Abrir Aplicaciones", "Open Applications"))
        alert.addButton(withTitle: tr("Salir", "Quit"))
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
        }
        exit(0)
    }
}
