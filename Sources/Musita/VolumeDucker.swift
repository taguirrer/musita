import AudioToolbox
import CoreAudio
import DictationCore
import Foundation

/// Turns the Mac's volume down a little while you dictate and back up when you stop, both as a fade.
/// It moves the volume of the output itself, so it works with whatever is playing (Spotify,
/// Music, Tidal, a video in the browser) and needs no permission. An output with no volume of
/// its own, as many HDMI screens and audio interfaces are, is left alone.
final class VolumeDucker {
    private static let secondsDown = 0.5
    private static let secondsUp = 0.9
    private static let stepsPerSecond = 40.0
    private static let notesKey = "loweredVolumes"

    /// The output turned down by the dictation under way.
    private struct Held {
        let device: AudioDeviceID
        let uid: String
        let volume: LoweredVolume
        /// The fade down got to its end.
        let settled: Bool
    }

    /// In order, off the main thread: a fade takes its time.
    private let queue = DispatchQueue(label: "musita.volume", qos: .userInitiated)
    /// Only touched on `queue`.
    private var held: Held?

    private let lock = NSLock()
    private var turn = 0

    // MARK: What the dictation asks for

    /// Whether any app has sound going to the output. To be asked before opening the
    /// microphone: a USB headset is a single device, in use as soon as either half of it is.
    static var isSomethingPlaying: Bool { defaultOutput().map(isPlaying) ?? false }

    /// Fades the volume down, if something was playing.
    /// - Parameters:
    ///   - isPlaying: asked off the main thread.
    ///   - then: told on the main queue, once faded, whether the volume is down.
    func lower(isPlaying: @escaping () -> Bool, then: ((Bool) -> Void)? = nil) {
        let turn = nextTurn()
        let output = Self.defaultOutput()
        queue.async {
            let isDown = output.map { self.fadeDown($0, isPlaying: isPlaying, turn: turn) } ?? false
            if let then { DispatchQueue.main.async { then(isDown) } }
        }
    }

    /// On the queue. Returns whether the volume is down.
    private func fadeDown(_ output: AudioDeviceID, isPlaying: () -> Bool, turn: Int) -> Bool {
        guard let uid = AudioInputs.uid(of: output) else { return false }
        putBackLeftovers(except: uid)
        // Still on its way up from the last dictation: it goes back to where it was before that.
        var note = notes[uid]
        guard note != nil || isPlaying(), !Self.isMuted(output), let current = Self.volume(of: output) else { return false }
        // Moved by the user since it was turned down: it goes back to where they left it.
        if let held, held.uid == uid, held.settled, held.volume.wasMoved(to: current) { note = nil }
        let volume = note.flatMap { $0.explains(current) ? $0 : nil }
            ?? LoweredVolume(original: current, quieter: Self.quieterVolume(than: current, on: output))
        guard volume.original > 0 else { return false }
        notes[uid] = volume
        // In a chat it may be down already.
        let end = volume.wasMoved(to: current) ? fade(output, from: current, to: volume.lowered, seconds: Self.secondsDown, turn: turn) : .arrived
        guard end != .moved else {
            held = nil
            leave(uid)
            return false
        }
        if held?.volume != volume { Log.write(String(format: "volume: lowered from %.2f to %.2f", volume.original, volume.lowered)) }
        held = Held(device: output, uid: uid, volume: volume, settled: end == .arrived)
        return true
    }

    /// Fades the volume back to where it was, unless the user moved it meanwhile.
    /// - Parameter atOnce: puts it back with no fade, before returning.
    func restore(atOnce: Bool = false) {
        let turn = nextTurn()
        let work = {
            defer { if atOnce { self.putBackLeftovers() } }
            guard let held = self.held else { return }
            self.held = nil
            // Unplugged meanwhile: its note stays, and it is put back when it is seen again.
            guard let current = Self.volume(of: held.device) else { return }
            if held.settled, held.volume.wasMoved(to: current) {
                return self.leave(held.uid)
            }
            guard !atOnce else { return }
            switch self.fade(held.device, from: current, to: held.volume.original, seconds: Self.secondsUp, turn: turn) {
            case .arrived:
                self.notes[held.uid] = nil
                Log.write(String(format: "volume: back to %.2f", held.volume.original))
            case .moved: self.leave(held.uid)
            case .interrupted: break
            }
        }
        if atOnce { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    /// Puts back what a crash left low. At launch.
    func recover() {
        queue.async { self.putBackLeftovers() }
    }

    /// Whether the output is a Bluetooth headset, which changes mode, and may change volume,
    /// when its microphone closes.
    static var outputIsBluetooth: Bool { defaultOutput().map(AudioInputs.isBluetooth) ?? false }

    /// The name of the output in use while it has no volume to move, nil while it has: now, and
    /// again whenever the output changes. For Settings to say so. Asked away from the main
    /// thread: while a microphone opens the system may not answer.
    static func fixedOutputs() -> AsyncStream<String?> {
        AsyncStream { continuation in
            let queue = DispatchQueue(label: "musita.output", qos: .userInitiated)
            let system = AudioObjectID(kAudioObjectSystemObject)
            let listener: AudioObjectPropertyListenerBlock = { _, _ in continuation.yield(fixedOutput()) }
            queue.async {
                var address = defaultOutputAddress
                AudioObjectAddPropertyListenerBlock(system, &address, queue, listener)
                continuation.yield(fixedOutput())
            }
            continuation.onTermination = { _ in
                queue.async {
                    var address = defaultOutputAddress
                    AudioObjectRemovePropertyListenerBlock(system, &address, queue, listener)
                }
            }
        }
    }

    private static func fixedOutput() -> String? {
        guard let output = defaultOutput(), volume(of: output) == nil else { return nil }
        return AudioInputs.string(output, kAudioObjectPropertyName)
    }

    // MARK: Fading

    /// A new request ends the fade under way.
    private func nextTurn() -> Int {
        lock.withLock {
            turn += 1
            return turn
        }
    }

    private enum FadeEnd {
        case arrived
        /// By another request, or by the output going away.
        case interrupted
        /// By the user, who moved the volume.
        case moved
    }

    private func fade(_ device: AudioDeviceID, from: Float, to: Float, seconds: Double, turn: Int) -> FadeEnd {
        var lastRead = from, lastSet = from
        // By the clock: moving the volume takes some milliseconds too.
        var next = Date()
        for volume in LoweredVolume.fade(from: from, to: to, steps: Int(seconds * Self.stepsPerSecond)) {
            guard lock.withLock({ self.turn == turn }), let current = Self.volume(of: device) else { return .interrupted }
            guard LoweredVolume.fadeExplains(current, lastRead: lastRead, lastSet: lastSet) else { return .moved }
            guard Self.setVolume(volume, of: device) else { return .interrupted }
            lastRead = current
            lastSet = volume
            next += 1 / Self.stepsPerSecond
            Thread.sleep(until: next)
        }
        return .arrived
    }

    /// The user moved the volume: it is theirs, and there is nothing to put back.
    private func leave(_ uid: String) {
        notes[uid] = nil
        Log.write("volume: moved meanwhile, left there")
    }

    /// The outputs turned down and not put back yet, by UID.
    private var notes: [String: LoweredVolume] {
        get {
            UserDefaults.standard.data(forKey: Self.notesKey)
                .flatMap { try? JSONDecoder().decode([String: LoweredVolume].self, from: $0) } ?? [:]
        }
        set {
            UserDefaults.standard.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: Self.notesKey)
        }
    }

    /// Puts back every output still low that is connected now; the others wait.
    private func putBackLeftovers(except uid: String? = nil) {
        for (left, volume) in notes where left != uid {
            guard let device = AudioInputs.deviceID(forUID: left), let current = Self.volume(of: device) else { continue }
            if volume.explains(current) {
                guard Self.setVolume(volume.original, of: device) else { continue }
                Log.write(String(format: "volume: put back to %.2f", volume.original))
            }
            notes[left] = nil
        }
    }

    // MARK: Core Audio

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    private static func read<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                                                 of device: AudioDeviceID, into value: T) -> T? {
        var address = address(selector, element), value = value
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static let defaultOutputAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                                         mElement: kAudioObjectPropertyElementMain)

    private static func defaultOutput() -> AudioDeviceID? {
        var address = defaultOutputAddress
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return nil }
        return device
    }

    /// Whether any app has sound going to it.
    private static func isPlaying(_ device: AudioDeviceID) -> Bool {
        read(kAudioDevicePropertyDeviceIsRunningSomewhere, of: device, into: UInt32(0)) == 1
    }

    private static func isMuted(_ device: AudioDeviceID) -> Bool {
        read(kAudioDevicePropertyMute, of: device, into: UInt32(0)) == 1
    }

    /// The volume the keys move, 0...1, keeping the balance; nil if it has none to move.
    private static func volume(of device: AudioDeviceID) -> Float? {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(device, &address),
              AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { return nil }
        return read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, of: device, into: Float32(0))
    }

    /// The volume that sounds `LoweredVolume.decibels` below where it is; nil if the output can't
    /// tell. From the decibels it is at, not by converting its volume to them: for a MacBook's
    /// speakers `VolumeScalarToDecibels` answers 15 dB off, and isn't the inverse of the other.
    /// Bluetooth speakers answer nonsense (a Bose, 10^34 dB), so the decibels only count if they
    /// lead back to the volume it is at.
    private static func quieterVolume(than volume: Float, on device: AudioDeviceID) -> Float? {
        // Some outputs have one volume for all, others one per channel, alike in their scale.
        for element in [kAudioObjectPropertyElementMain, 1] {
            guard let decibels = read(kAudioDevicePropertyVolumeDecibels, element, of: device, into: Float32(0)),
                  let same = read(kAudioDevicePropertyVolumeDecibelsToScalar, element, of: device, into: decibels),
                  abs(same - volume) < 0.02 else { continue }
            return read(kAudioDevicePropertyVolumeDecibelsToScalar, element, of: device, into: Float32(decibels - LoweredVolume.decibels))
        }
        return nil
    }

    private static func setVolume(_ volume: Float, of device: AudioDeviceID) -> Bool {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var value = Float32(volume)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }
}
