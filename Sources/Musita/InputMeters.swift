import CoreAudio
import Foundation

/// How loud every microphone is right now, to show in Settings which one hears the user.
/// Each is opened straight from Core Audio and only measured: nothing is kept. It listens only
/// while it is shown, since the microphone indicator lights up meanwhile. Opening a microphone
/// can take seconds, so none is opened or closed on the main thread.
final class InputMeters: ObservableObject {
    /// Recent RMS level (0...1) by device UID.
    @Published private(set) var levels: [String: Float] = [:]
    /// Devices that have given nothing (below `AudioInputs.deadLevel`) for a while.
    @Published private(set) var silent: Set<String> = []

    /// Settings is showing the meters.
    var isShown = false { didSet { update() } }
    /// The microphones to measure.
    var inputs: [AudioInput] = [] { didSet { if inputs != oldValue { update() } } }
    /// The microphone dictations record from. A Bluetooth one or an iPhone is measured only if it
    /// is this one, so opening Settings doesn't put every headset in its call mode or take the
    /// phone over.
    var chosenUID: String? { didSet { if chosenUID != oldValue { update() } } }
    /// Microphone access is granted; without it every device would read as silent.
    var isAllowed = false { didSet { if isAllowed != oldValue { update() } } }

    /// How long a device must stay dead before it is called silent.
    private static let patience: TimeInterval = 1.5
    private var taps: [String: Tap] = [:]
    private var timer: Timer?
    private let isPreview: Bool

    init(preview levels: [String: Float]? = nil) {
        isPreview = levels != nil
        if let levels {
            self.levels = levels
            silent = Set(levels.filter { $0.value < AudioInputs.deadLevel }.keys)
        }
    }

    private func update() {
        guard !isPreview else { return }
        let wanted = isShown && isAllowed ? Set(inputs.filter(measures).map(\.uid)) : []
        for (uid, tap) in taps where !wanted.contains(uid) {
            tap.stop()
            taps[uid] = nil
        }
        for uid in wanted where taps[uid] == nil {
            let tap = Tap(uid: uid)
            taps[uid] = tap
            tap.start()
        }
        if taps.isEmpty {
            timer?.invalidate()
            timer = nil
            if !levels.isEmpty { levels = [:] }
            if !silent.isEmpty { silent = [] }
        } else if timer == nil {
            let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.read() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    /// Whether `uid` is being measured (or would be, once Settings shows it).
    func measures(_ input: AudioInput) -> Bool {
        isPreview ? levels[input.uid] != nil : !(input.isBluetooth || input.isPhone) || input.uid == chosenUID
    }

    private func read() {
        let now = Date()
        var levels: [String: Float] = [:], silent: Set<String> = []
        for (uid, tap) in taps {
            // Nothing to show until the device is open.
            guard let reading = tap.read() else { continue }
            levels[uid] = reading.level
            let since = reading.lastHeard ?? reading.started
            if now.timeIntervalSince(since) >= Self.patience { silent.insert(uid) }
        }
        self.levels = levels
        if self.silent != silent { self.silent = silent }
    }

    /// One device opened for input, its audio measured as it arrives.
    private final class Tap {
        private let uid: String
        /// The device is opened and closed here, and `opened` touched only here. Each has its
        /// own, so that a slow one doesn't hold up the rest.
        private let control = DispatchQueue(label: "musita.meter.control", qos: .userInitiated)
        private var opened: (device: AudioDeviceID, procID: AudioDeviceIOProcID)?
        private let queue = DispatchQueue(label: "musita.meter")
        private let lock = NSLock()
        /// When the device was open; nil until then.
        private var started: Date?
        private var isStopped = false
        private var loudest: Float = 0
        private var lastHeard: Date?

        init(uid: String) { self.uid = uid }

        func start() { control.async { self.open() } }

        private func open() {
            // Settings may have been left while this waited.
            guard !lock.withLock({ isStopped }), let device = AudioInputs.deviceID(forUID: uid) else { return }
            var procID: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, queue) { [weak self] _, input, _, _, _ in
                self?.measure(input)
            }
            guard status == noErr, let procID else { return }
            guard AudioDeviceStart(device, procID) == noErr else {
                AudioDeviceDestroyIOProcID(device, procID)
                return
            }
            opened = (device, procID)
            lock.withLock { started = Date() }
        }

        /// The device's own format, which for input is 32-bit float on macOS.
        private func measure(_ input: UnsafePointer<AudioBufferList>) {
            var sum: Float = 0, count = 0
            for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                guard let data = buffer.mData else { continue }
                let samples = data.assumingMemoryBound(to: Float.self)
                let n = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                for index in 0..<n { sum += samples[index] * samples[index] }
                count += n
            }
            guard count > 0 else { return }
            let level = (sum / Float(count)).squareRoot()
            lock.withLock {
                loudest = max(loudest, level)
                if level >= AudioInputs.deadLevel { lastHeard = Date() }
            }
        }

        /// The loudest level since the last read, when the device last gave anything and since
        /// when it is open; nil if it isn't.
        func read() -> (level: Float, lastHeard: Date?, started: Date)? {
            lock.withLock {
                guard let started else { return nil }
                defer { loudest = 0 }
                return (loudest, lastHeard, started)
            }
        }

        func stop() {
            lock.withLock { isStopped = true }
            control.async {
                guard let (device, procID) = self.opened else { return }
                AudioDeviceStop(device, procID)
                AudioDeviceDestroyIOProcID(device, procID)
                self.opened = nil
            }
        }
    }
}
