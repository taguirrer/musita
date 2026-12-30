import AudioToolbox
import DictationCore
import Engines
import Foundation

/// Reads one text aloud in a voice made from the user's, with the program scripts/build-voice.sh
/// builds. It is started for each text and gone once it has said it, or at once if it is stopped:
/// it takes about 3.5 GB, which shouldn't add to what dictating needs.
final class OwnVoiceReader {
    enum Event {
        case speaking
        case finished
        /// It couldn't go on. `rest` is what wasn't said to the end.
        case failed(rest: String)
    }

    private static let folder = EngineLocator.supportFolder.appendingPathComponent("ReadingVoice")
    private static let program = folder.appendingPathComponent("musita-voice")
    private static let model = folder.appendingPathComponent("model")
    private static let voice = folder.appendingPathComponent("voice.sealed")

    static var isInstalled: Bool {
        [program, model, voice].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Without a sound for this long, it isn't coming.
    private static let patience: TimeInterval = 20

    private let text: String
    private let onEvent: (Event) -> Void
    /// Everything below is only touched here.
    private let queue = DispatchQueue(label: "own-voice", qos: .userInitiated)
    private var process: Process?
    private var sound = OwnVoice.Sound()
    private var player: AudioQueueRef?
    private var pieces: [String] = []
    /// Buffers given to the player that it hasn't played yet, and the samples in them.
    private var unplayed = 0
    private var ready = 0
    private var isPlaying = false
    private var isPaused = false
    /// The program has said all it is going to say.
    private var isComplete = false
    private var isOver = false
    private var lastSign = Date()
    private var watch: DispatchSourceTimer?
    private let began = Date()

    /// - Parameter onEvent: called on the main thread; nothing after `stop()` is of interest.
    init(_ text: String, onEvent: @escaping (Event) -> Void) {
        self.text = text
        self.onEvent = onEvent
        queue.async { self.start() }
    }

    func pause() {
        queue.async {
            self.isPaused = true
            if self.isPlaying, let player = self.player { AudioQueuePause(player) }
        }
    }

    func resume() {
        queue.async {
            self.isPaused = false
            if self.isPlaying, let player = self.player { AudioQueueStart(player, nil) }
        }
    }

    func stop() { queue.async { self.close() } }

    // MARK: The program

    private func start() {
        guard !isOver else { return }
        pieces = OwnVoice.pieces(of: text)
        guard !pieces.isEmpty else { return end(.finished) }
        guard Self.hasMemory else { return fail("the Mac is short of memory") }
        guard let key = VoiceKey.readingVoice(), let sealed = try? Data(contentsOf: Self.voice),
              let voice = try? OwnVoice.Voice(sealed: sealed, key: key),
              let order = try? JSONEncoder().encode(OwnVoice.Order(voice: voice, pieces: pieces)) else { return fail("can't open the voice") }
        guard makePlayer() else { return fail("there is nothing to play it on") }

        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Self.program
        process.arguments = [Self.model.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        do { try process.run() } catch { return fail("its program doesn't start") }
        self.process = process
        lastSign = Date()

        DispatchQueue.global(qos: .userInitiated).async {
            // If the program is gone, an error rather than a signal that would end the app.
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? input.fileHandleForWriting.write(contentsOf: order)
            try? input.fileHandleForWriting.close()
        }
        Thread.detachNewThread { [weak self] in
            while true {
                let data = output.fileHandleForReading.availableData
                guard !data.isEmpty else { break }
                self?.queue.async { self?.received(data) }
            }
            self?.queue.async { self?.programEnded() }
        }

        let watch = DispatchSource.makeTimerSource(queue: queue)
        watch.schedule(deadline: .now() + 1, repeating: 1)
        watch.setEventHandler { [weak self] in
            guard let self, !self.isComplete, Date().timeIntervalSince(self.lastSign) > Self.patience else { return }
            self.process?.kill()
            self.isComplete = true
            self.playedAll()
        }
        watch.resume()
        self.watch = watch
    }

    private func received(_ data: Data) {
        guard !isOver, !isComplete else { return }
        lastSign = Date()
        play(sound.add(data))
    }

    private func programEnded() {
        guard !isOver, !isComplete else { return }
        isComplete = true
        startPlaying()
        playedAll()
    }

    /// macOS calls it critical when it is about to close apps.
    private static var hasMemory: Bool {
        var level: Int32 = 1, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) != 0 || level < 4
    }

    // MARK: The sound

    /// An audio queue, which goes on by itself when the output changes, as when headphones are plugged in.
    private func makePlayer() -> Bool {
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(OwnVoice.sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        return AudioQueueNewOutputWithDispatchQueue(&player, &format, 0, queue) { [weak self] player, buffer in
            AudioQueueFreeBuffer(player, buffer)
            guard let self, !self.isOver else { return }
            self.unplayed -= 1
            self.playedAll()
        } == noErr
    }

    private func play(_ samples: [Float]) {
        guard !samples.isEmpty, let player else { return }
        var buffer: AudioQueueBufferRef?
        let bytes = samples.count * 4
        guard AudioQueueAllocateBuffer(player, UInt32(bytes), &buffer) == noErr, let buffer else { return }
        samples.withUnsafeBytes { buffer.pointee.mAudioData.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        buffer.pointee.mAudioDataByteSize = UInt32(bytes)
        guard AudioQueueEnqueueBuffer(player, buffer, 0, nil) == noErr else { return }
        unplayed += 1
        ready += samples.count
        // With a little in hand, so that a slow moment isn't heard.
        if ready >= OwnVoice.sampleRate / 2 { startPlaying() }
    }

    private func startPlaying() {
        guard !isPlaying, ready > 0, let player else { return }
        isPlaying = true
        if !isPaused, AudioQueueStart(player, nil) != noErr { return fail("the sound doesn't start") }
        Log.write(String(format: "voice: own voice, first sound after %.1f s", Date().timeIntervalSince(began)))
        tell(.speaking)
    }

    /// The end, if there is nothing left to play nor to come.
    private func playedAll() {
        guard !isOver, isComplete, unplayed == 0 else { return }
        sound.complete == pieces.count ? end(.finished) : fail("its program stopped")
    }

    // MARK: The end

    private func fail(_ why: String) {
        guard !isOver else { return }
        Log.write("voice: own voice failed after \(sound.complete) of \(pieces.count) pieces: \(why)")
        end(.failed(rest: pieces.isEmpty ? text : pieces.dropFirst(sound.complete).joined(separator: "\n")))
    }

    private func end(_ event: Event) {
        close()
        tell(event)
    }

    private func close() {
        guard !isOver else { return }
        isOver = true
        watch?.cancel()
        watch = nil
        process?.kill()
        process = nil
        if let player { AudioQueueDispose(player, true) }
        player = nil
    }

    private func tell(_ event: Event) { DispatchQueue.main.async { self.onEvent(event) } }
}

private extension Process {
    /// At once: it has nothing to save.
    func kill() { if isRunning { Darwin.kill(processIdentifier, SIGKILL) } }
}
