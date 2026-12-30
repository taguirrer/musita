import DictationCore
import Engines
import Foundation

/// Reads one text aloud in a voice made from the user's, with the program scripts/build-voice.sh
/// builds. It is started for each text and gone once it has said it, or at once if it is stopped:
/// it takes about 3.5 GB, which shouldn't add to what dictating needs. On the main thread.
final class OwnVoiceReader {
    /// It is heard from now.
    var onStart: () -> Void = {}
    /// All of it has been heard.
    var onEnd: () -> Void = {}
    /// It can't go on. It comes with what is left to read.
    var onFailure: (String) -> Void = { _ in }

    private static let folder = EngineLocator.supportFolder.appendingPathComponent("ReadingVoice")
    private static let program = folder.appendingPathComponent("musita-voice")
    private static let model = folder.appendingPathComponent("model")
    private static let voice = folder.appendingPathComponent("voice.sealed")

    static var isInstalled: Bool {
        [program, model, voice].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Without a sign of the program for this long, it isn't coming.
    private static let patience: TimeInterval = 20

    private let text: String
    private let pieces: [String]
    private let player: LouderVoice
    private var process: Process?
    private var sound = OwnVoice.Sound()
    /// The first moment of sound, until there is enough that a slow one after it isn't heard.
    private var held: [Float]? = []
    /// The program has said all it is going to say.
    private var isComplete = false
    private var isOver = false
    private var began = Date()
    private var lastSign = Date()
    private var watch: Timer?

    /// - Parameter decibels: how much louder than usual, for an output that has been turned down.
    init(_ text: String, louderBy decibels: Float) {
        self.text = text
        pieces = OwnVoice.pieces(of: text)
        player = LouderVoice(decibels: decibels)
        player.onStart = { [weak self] in
            guard let self else { return }
            Log.write(String(format: "voice: own voice, first sound after %.1f s", Date().timeIntervalSince(self.began)))
            self.onStart()
        }
        player.onEnd = { [weak self] in self?.heardAll() }
        // It isn't known how much of what it had was heard: twice is better than not at all.
        player.onFailure = { [weak self] in self?.fail("the sound doesn't play", rest: text) }
    }

    func start() {
        began = Date()
        // Asking the Keychain takes a moment.
        DispatchQueue.global(qos: .userInitiated).async { [pieces] in
            let order = Self.order(pieces)
            DispatchQueue.main.async { self.launch(order) }
        }
    }

    func pause() { player.pause() }

    func resume() { player.resume() }

    func stop() {
        guard !isOver else { return }
        isOver = true
        watch?.invalidate()
        process?.kill()
        player.stop()
    }

    // MARK: The program

    private static func order(_ pieces: [String]) -> Data? {
        guard let key = VoiceKey.readingVoice(), let sealed = try? Data(contentsOf: voice),
              let voice = try? OwnVoice.Voice(sealed: sealed, key: key) else { return nil }
        return try? JSONEncoder().encode(OwnVoice.Order(voice: voice, pieces: pieces))
    }

    private func launch(_ order: Data?) {
        guard !isOver else { return }
        guard !pieces.isEmpty else {  // nothing that can be said
            stop()
            return onEnd()
        }
        guard Self.hasMemory else { return fail("the Mac is short of memory", rest: text) }
        guard let order else { return fail("can't open the voice", rest: text) }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Self.program
        process.arguments = [Self.model.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        do { try process.run() } catch { return fail("its program doesn't start", rest: text) }
        self.process = process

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
                DispatchQueue.main.async { self?.received(data) }
            }
            DispatchQueue.main.async { self?.saidAll() }
        }

        lastSign = Date()
        let watch = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, !self.isComplete, Date().timeIntervalSince(self.lastSign) > Self.patience else { return }
            self.process?.kill()  // which ends its output
        }
        RunLoop.main.add(watch, forMode: .common)
        self.watch = watch
    }

    private func received(_ data: Data) {
        guard !isOver else { return }
        lastSign = Date()
        let samples = sound.add(data)
        guard let held else { return player.add(samples, rate: OwnVoice.sampleRate) }
        self.held = held + samples
        if held.count + samples.count >= OwnVoice.sampleRate / 2 { release() }
    }

    private func release() {
        guard let held else { return }
        self.held = nil
        player.add(held, rate: OwnVoice.sampleRate)
    }

    private func saidAll() {
        guard !isOver else { return }
        isComplete = true
        release()
        player.complete()
    }

    private func heardAll() {
        guard !isOver else { return }
        guard sound.complete == pieces.count else {
            return fail("its program stopped", rest: pieces.dropFirst(sound.complete).joined(separator: "\n"))
        }
        stop()
        onEnd()
    }

    /// macOS calls it critical when it is about to close apps.
    private static var hasMemory: Bool {
        var level: Int32 = 1, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) != 0 || level < 4
    }

    private func fail(_ why: String, rest: String) {
        guard !isOver else { return }
        Log.error("voice: own voice failed after \(sound.complete) of \(pieces.count) pieces: \(why)")
        stop()
        onFailure(rest)
    }
}

private extension Process {
    /// At once: it has nothing to save.
    func kill() { if isRunning { Darwin.kill(processIdentifier, SIGKILL) } }
}
