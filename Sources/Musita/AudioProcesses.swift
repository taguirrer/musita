import AppKit
import CoreAudio
import DictationCore

/// The programs using the Mac's audio, from Core Audio. Needs no permission.
enum AudioProcesses {
    /// All but Musita.
    static func others() -> [AudioProcess] {
        var address = globalAddress(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).compactMap { id in
            guard let pid = number(id, kAudioProcessPropertyPID).map({ pid_t(bitPattern: $0) }), pid != getpid() else { return nil }
            let path = path(of: pid)
            let listens = number(id, kAudioProcessPropertyIsRunningInput) == 1 && !hearsOnlyTheMac(path), plays = number(id, kAudioProcessPropertyIsRunningOutput) == 1
            return AudioProcess(id: id, bundleID: AudioInputs.string(id, kAudioProcessPropertyBundleID) ?? "", path: path,
                                usesMicrophone: listens, plays: plays, isStudio: listens && plays && isStudio(path))
        }
    }

    static func own() -> [AudioObjectID] {
        var address = globalAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid(), id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? [id] : []
    }

    /// The name people know an app by, given what `AudioProcess.app` says; nil if it isn't one.
    static func name(of app: String) -> String? {
        guard app.hasSuffix(".app") else { return nil }
        let name = FileManager.default.displayName(atPath: app)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// Apps for music and video say so in their category; these don't.
    private static let studios: Set<String> = ["com.cockos.reaper", "com.ableton.live", "com.obsproject.obs-studio"]

    private static func isStudio(_ path: String) -> Bool {
        guard let app = AudioProcess.bundle(of: path), let info = Bundle(path: app)?.infoDictionary else { return false }
        if let id = info["CFBundleIdentifier"] as? String, studios.contains(id.lowercased()) { return true }
        return ["public.app-category.music", "public.app-category.video"].contains(info["LSApplicationCategoryType"] as? String)
    }

    private static func hearsOnlyTheMac(_ path: String) -> Bool {
        guard let app = AudioProcess.bundle(of: path), let bundle = Bundle(path: app) else { return false }
        // Chrome only has its reasons in its translations, which this looks at too.
        return AudioProcess.hearsOnlyTheMac { bundle.object(forInfoDictionaryKey: $0) != nil }
    }

    private static func path(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = globalAddress(selector)
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}

/// Looks every couple of seconds whether some app is in a call.
final class CallWatcher {
    /// On the main queue.
    var onEvent: (CallWatch.Event) -> Void = { _ in }
    /// The call's app has fallen silent, since then in system uptime, or is heard again (nil).
    /// On the main queue. If it stays silent the next to come is `.ended`.
    var onSilence: (TimeInterval?) -> Void = { _ in }
    /// The app in a call now, on the main queue.
    private(set) var current: String?
    /// Whether its app has just fallen silent, so the call may be over. On the main queue.
    private(set) var isSilent = false

    private static let interval = 2.0
    private let queue = DispatchQueue(label: "musita.callwatch", qos: .utility)
    private var timer: DispatchSourceTimer?

    var isOn: Bool {
        get { timer != nil }
        set {
            guard newValue != isOn else { return }
            timer?.cancel()
            timer = nil
            current = nil
            isSilent = false
            guard newValue else { return }
            var watch = CallWatch()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            // With room for the system to do it along with other work.
            timer.schedule(deadline: .now() + 1, repeating: Self.interval, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self, weak timer] in
                let before = watch.silentSince
                let event = watch.look(at: AudioProcesses.others(), now: ProcessInfo.processInfo.systemUptime)
                let app = watch.current, silence = watch.silentSince
                if event == nil, silence == before { return }
                DispatchQueue.main.async {
                    guard let self, let timer, self.timer === timer else { return }
                    self.isSilent = silence != nil
                    // A call that is over isn't silent any more, but nor is it heard again.
                    let isOver = if case .ended = event { true } else { false }
                    if silence != before, !isOver { self.onSilence(silence) }
                    if let event {
                        self.current = app
                        self.onEvent(event)
                    }
                }
            }
            timer.resume()
            self.timer = timer
        }
    }
}
