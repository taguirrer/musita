import AVFoundation
import CoreAudio
import DictationCore

/// Records what the Mac plays during a meeting, as 16 kHz mono: the people on the other side
/// of a call, whom the microphone doesn't hear when the user wears headphones.
///
/// It listens through a Core Audio process tap, which takes a copy of what some programs play
/// without changing what is heard. macOS asks once for permission to record system audio; if it
/// is denied nothing fails, the tap only gives zeros.
final class CallRecorder {
    /// What is recorded besides the microphone.
    enum Source: String {
        /// Only the app that holds the call, from when it does.
        case call
        /// Everything that plays, but Musita.
        case everything
        case off
    }

    /// How the UIDs of the devices it makes start: they aren't microphones to choose from.
    static let deviceUID = "musita.call."

    /// Something is playing and only zeros come: the permission may be missing. Once per
    /// recording, on the main queue.
    var onSilence: () -> Void = {}
    /// The call can't be recorded, on the main queue. Once per recording.
    var onFailure: () -> Void = {}

    static let permissionPage = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// Seconds of zeros before `onSilence`. A call where nobody talks yet is also silent.
    private static let silencePatience = 30.0

    /// Taps are made and undone here: macOS may take its time, as when it asks for permission.
    private let queue = DispatchQueue(label: "musita.call")
    private let lock = NSLock()
    private var session: Session?

    /// One recording. Its track is behind the lock; the rest is only touched on the queue.
    private final class Session {
        let source: Source
        let start = mach_absolute_time()
        var track = TimedTrack()
        var hasTap = false
        var hasSound = false
        var isOver = false

        var finder = CallFinder()
        var tap: Tap?
        var tapped: [AudioObjectID] = []
        var tappedAt = 0.0
        var saidSilence = false
        var saidFailure = false
        var timer: DispatchSourceTimer?

        init(source: Source) { self.source = source }

        /// Seconds since the start at a host time; negative before it.
        func seconds(at time: UInt64 = mach_absolute_time()) -> Double {
            time >= start ? AVAudioTime.seconds(forHostTime: time - start) : -AVAudioTime.seconds(forHostTime: start - time)
        }
    }

    func start(_ source: Source) {
        guard source != .off else { return }
        let session = Session(source: source)
        lock.withLock { self.session = session }
        // Looked at every second: the call may start after the recording, or move to another app.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1)
        timer.setEventHandler { [weak self] in self?.look(session) }
        queue.async { session.timer = timer }
        timer.resume()
    }

    /// Stops, and returns what is left from sample `start` on and the levels of it all.
    @discardableResult
    func stop(from start: Int = 0) -> (samples: [Float], levels: [Float]) {
        guard let session = lock.withLock({ self.session }) else { return ([], []) }
        let rest = lock.withLock {
            self.session = nil
            session.isOver = true
            return (session.track.samples(from: start), session.track.levels)
        }
        queue.async {
            session.timer?.cancel()
            session.timer = nil
            session.tap = nil
        }
        return rest
    }

    /// Whether there is a call being recorded now.
    var isHearing: Bool { lock.withLock { session?.hasTap ?? false } }

    /// Seconds since `start`; nil when not recording.
    var elapsed: Double? { lock.withLock { session?.seconds() } }

    /// Seconds from `start` to a host time; nil when not recording.
    func seconds(at time: UInt64) -> Double? { lock.withLock { session?.seconds(at: time) } }

    /// How loud it has been since `start`, every 20 ms: see `EchoGate`.
    var levels: [Float] { lock.withLock { session?.track.levels ?? [] } }

    /// What has been recorded from sample `start` on. Sample n was heard n/16000 s after `start`.
    func samples(from start: Int) -> [Float] {
        lock.withLock {
            guard let session else { return [] }
            // While nothing plays no audio comes, and the turn before it has to end all the
            // same. A second behind, for the audio still on its way.
            session.track.fill(to: Int((session.seconds() - 1) * Double(Audio.sampleRate)))
            return session.track.samples(from: start)
        }
    }

    func discard(upTo index: Int) { lock.withLock { session?.track.discard(upTo: index) } }

    // MARK: On the queue

    private func look(_ session: Session) {
        guard !lock.withLock({ session.isOver }) else { return }
        let others = AudioProcesses.others()
        let isPlaying: Bool
        switch session.source {
        case .off: return
        case .everything:
            isPlaying = others.contains(where: \.plays)
            if session.tap == nil, !session.saidFailure { open(.everythingBut(AudioProcesses.own()), in: session) }
        case .call:
            let wanted = session.finder.processes(in: others)
            isPlaying = others.contains { $0.plays && wanted.contains($0.id) }
            if wanted != session.tapped {
                session.tapped = wanted
                close(session)
                if !wanted.isEmpty { open(.only(wanted), in: session) }
            }
        }
        let hasSound = lock.withLock { session.hasSound }
        if session.tap != nil, !hasSound, isPlaying, !session.saidSilence, session.seconds() - session.tappedAt >= Self.silencePatience {
            session.saidSilence = true
            Log.write("call: something is playing and no audio comes")
            DispatchQueue.main.async(execute: onSilence)
        }
    }

    private func open(_ what: Tap.What, in session: Session) {
        do {
            session.tap = try Tap(what) { [weak self, weak session] samples, time in
                guard let self, let session else { return }
                let position = Int(max(0, session.seconds(at: time)) * Double(Audio.sampleRate))
                self.lock.withLock {
                    guard !session.isOver else { return }
                    session.track.append(samples, at: position)
                    if !session.hasSound { session.hasSound = samples.contains { $0 != 0 } }
                }
            }
            session.tappedAt = session.seconds()
            lock.withLock { session.hasTap = true }
            Log.write("call: recording " + what.line)
        } catch {
            Log.write("call: \(error.localizedDescription)")
            guard !session.saidFailure else { return }
            session.saidFailure = true
            DispatchQueue.main.async(execute: onFailure)
        }
    }

    private func close(_ session: Session) {
        guard session.tap != nil else { return }
        session.tap = nil
        lock.withLock { session.hasTap = false }
        Log.write("call: the app's audio changed or ended")
    }
}

/// A process tap being recorded, until it is let go of. A tap is read as the input of a device
/// made for it; the device has nothing else in it, so changing headphones mid-call doesn't
/// matter to it.
private final class Tap {
    enum What {
        case only([AudioObjectID])
        case everythingBut([AudioObjectID])

        var line: String {
            switch self {
            case let .only(ids): return "the call's app (\(ids.count) processes)"
            case .everythingBut: return "all that plays"
            }
        }
    }

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var capture: InputCapture?

    init(_ what: What, deliver: @escaping ([Float], UInt64) -> Void) throws {
        let description: CATapDescription
        switch what {
        case let .only(ids): description = CATapDescription(monoMixdownOfProcesses: ids)
        case let .everythingBut(ids): description = CATapDescription(monoGlobalTapButExcludeProcesses: ids)
        }
        description.name = "Musita"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        let made = AudioHardwareCreateProcessTap(description, &tap)
        guard made == noErr else { throw EngineError("can't tap the audio (\(made))") }

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Musita",
            kAudioAggregateDeviceUIDKey: CallRecorder.deviceUID + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        let built = AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device)
        guard built == noErr else {
            close()
            throw EngineError("can't make a device for the tap (\(built))")
        }
        let capture = InputCapture(device: device, deliver: deliver)
        if let reason = capture.start() {
            close()
            throw EngineError(reason)
        }
        self.capture = capture
    }

    deinit { close() }

    private func close() {
        capture?.stop()
        capture = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }
}
