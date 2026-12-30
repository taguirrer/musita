import AVFoundation
import CoreAudio
import DictationCore

/// Records a microphone as 16 kHz mono while a dictation lasts. The microphone is only open
/// between `start` and `stop`, so the orange indicator shows exactly when it listens.
///
/// It reads the device straight from Core Audio rather than through AVAudioEngine. The engine
/// ties its input to the output device: when they differ (Bluetooth headphones playing, the
/// built-in microphone recording) it records through an aggregate of the two, and choosing a
/// microphone for it then either fails to start or delivers nothing.
final class Recorder {
    /// Level of the latest slice of audio (RMS, 0...1), on the main queue.
    var onLevel: (Float) -> Void = { _ in }

    /// Microphones are opened here, one at a time and never on the main thread: an iPhone's can
    /// take seconds to answer.
    private let queue = DispatchQueue(label: "musita.microphone", qos: .userInteractive)
    /// Everything below is behind the lock. The open microphone; nil until it has opened.
    private var capture: InputCapture?
    /// Goes up with every `start`, and with a `stop` that comes before the microphone is open:
    /// one opened for a turn that has passed is closed again, and what it hears isn't kept.
    private var turn = 0
    private var samples: [Float] = []
    /// Samples let go of since `start` (see `discard`). Indexes stay counted from the start.
    private var droppedCount = 0
    /// Host time of the first audio; nil until it comes.
    private var firstHeard: UInt64?
    /// How much had been recorded when the start chime was played; nil once it has been taken out.
    private var chimeMark: Int?
    private let chimeRemover = ChimeRemover()
    private let lock = NSLock()

    /// Asks for the microphone and returns at once. `stop` may come before it has opened.
    /// - Parameters:
    ///   - deviceUID: the microphone to use; nil, or one that isn't connected, records from the
    ///     system's default input.
    ///   - beforeOpening: called right before the microphone is opened, off the main queue.
    ///   - onOpen: called on the main queue once it is open, or with why it couldn't be, which is
    ///     told even after a `stop`: the user spoke for nothing.
    ///   - onFirstAudio: called once on the main queue when the microphone delivers its first
    ///     audio, which is when recording really begins: a microphone takes a moment to wake.
    func start(deviceUID: String?, beforeOpening: @escaping () -> Void = {}, onOpen: @escaping (Error?) -> Void,
               onFirstAudio: @escaping () -> Void = {}) {
        let turn = lock.withLock {
            self.turn += 1
            samples = []
            droppedCount = 0
            chimeMark = nil
            firstHeard = nil
            return self.turn
        }
        queue.async {
            // Stopped while another microphone was being opened.
            guard self.lock.withLock({ self.turn == turn }) else { return }
            beforeOpening()
            do {
                let capture = try self.open(deviceUID, turn: turn, onFirstAudio: onFirstAudio)
                let isWanted = self.lock.withLock {
                    guard self.turn == turn else { return false }
                    self.capture = capture
                    return true
                }
                guard isWanted else {
                    Log.write("recording: stopped before the microphone opened")
                    return capture.stop()
                }
                DispatchQueue.main.async { onOpen(nil) }
            } catch {
                DispatchQueue.main.async { onOpen(error) }
            }
        }
    }

    /// Opens the microphone for a turn. On the queue.
    private func open(_ deviceUID: String?, turn: Int, onFirstAudio: @escaping () -> Void) throws -> InputCapture {
        let chosen = deviceUID.flatMap(AudioInputs.deviceID(forUID:))
        if deviceUID != nil, chosen == nil { Log.write("recording: the chosen microphone isn't connected, using the default") }
        guard let device = chosen ?? AudioInputs.defaultInputID() else {
            throw EngineError(tr("No hay ningún micrófono disponible", "No microphone available"))
        }
        var heard = false
        let capture = InputCapture(device: device) { [weak self] converted, time in
            guard let self else { return }
            let level = Audio.rms(converted[...])
            let isWanted = self.lock.withLock {
                guard self.turn == turn else { return false }
                self.samples += converted
                if self.firstHeard == nil { self.firstHeard = time }
                return true
            }
            guard isWanted else { return }
            if !heard {
                heard = true
                DispatchQueue.main.async(execute: onFirstAudio)
            }
            DispatchQueue.main.async { self.onLevel(level) }
        }
        if let reason = capture.start() {
            Log.error("recording: can't open the microphone: \(reason)")
            throw EngineError(tr("No se pudo abrir el micrófono", "Couldn't open the microphone"))
        }
        return capture
    }

    /// When the first sample was heard, in host time; nil until there is one.
    var startedAt: UInt64? { lock.withLock { firstHeard } }

    /// How much has been recorded so far, in samples.
    var count: Int { lock.withLock { droppedCount + samples.count } }

    /// How many samples from the start have been let go of; `stop` returns what comes after them.
    var dropped: Int { lock.withLock { droppedCount } }

    /// The start chime is about to sound: it is taken out of what is recorded from here on.
    func expectChime() { lock.withLock { chimeMark = droppedCount + samples.count } }

    /// Takes the chime out once it has been recorded whole, or at the end. Holding the lock.
    private func removeChime(atEnd: Bool) {
        guard let mark = chimeMark, atEnd || droppedCount + samples.count >= mark + ChimeRemover.samplesNeeded else { return }
        chimeMark = nil
        if chimeRemover?.remove(from: &samples, after: mark - droppedCount) == true {
            Log.write("recording: took the start sound out")
        }
    }

    /// What has been recorded from `start` on, while recording goes on.
    func samples(from start: Int) -> [Float] {
        lock.withLock {
            removeChime(atEnd: false)
            let index = max(0, start - droppedCount)
            return index < samples.count ? Array(samples[index...]) : []
        }
    }

    /// Lets go of the audio before `index`, already transcribed: an hour is 230 MB otherwise.
    func discard(upTo index: Int) {
        lock.withLock {
            let count = min(samples.count, index - droppedCount)
            guard count > 0 else { return }
            samples.removeFirst(count)
            droppedCount += count
        }
    }

    /// Stops and returns what was recorded. If the microphone is still opening it doesn't wait
    /// for it: it is closed as soon as it has opened.
    func stop() -> [Float] {
        let capture = lock.withLock {
            let open = self.capture
            self.capture = nil
            if open == nil { turn += 1 }
            return open
        }
        // Not holding the lock: the last of the audio is still coming in.
        capture?.stop()
        return lock.withLock {
            removeChime(atEnd: true)
            let recorded = samples
            samples = []
            return recorded
        }
    }
}
