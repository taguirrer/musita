import AVFoundation
import DictationCore

/// Plays what a speech synthesizer writes, or the user's own voice, louder than by itself: a voice already reads at
/// its full volume, so where the output's has been turned down it can only be made up for here.
/// Its loudest peaks would go over the top, and a limiter holds them. On the main thread.
final class LouderVoice {
    /// It is heard from now.
    var onStart: () -> Void = {}
    /// All of it has been heard.
    var onEnd: () -> Void = {}
    /// It can't play.
    var onFailure: () -> Void = {}

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    /// What is still to be heard, by its place in the text.
    private var pending: [(place: Int, audio: AVAudioPCMBuffer)] = []
    private var count = 0
    /// The voice has written everything.
    private var isComplete = false
    private var isPaused = false
    private var isOver = false
    /// Goes up when what is queued is queued again: what the player drops isn't heard.
    private var round = 0
    private var observer: NSObjectProtocol?

    init(decibels: Float) {
        engine.attach(player)
        engine.attach(limiter)
        AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, decibels, 0)
        // The output changed, or a headset its mode, and the engine has stopped.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.startAgain()
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// The next piece of the voice.
    func add(_ buffer: AVAudioBuffer) {
        guard !isOver, let spoken = buffer as? AVAudioPCMBuffer, spoken.frameLength > 0 else { return }
        guard let audio = Self.standard(spoken) else { return fail() }
        let isFirst = count == 0
        if isFirst {
            engine.connect(player, to: limiter, format: audio.format)
            engine.connect(limiter, to: engine.mainMixerNode, format: audio.format)
        }
        pending.append((count, audio))
        queue(count, audio)
        count += 1
        guard isFirst else { return }
        play()
        if !isOver { onStart() }
    }

    /// The next piece of a voice that comes as plain samples.
    func add(_ samples: [Float], rate: Int) {
        guard !samples.isEmpty, let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        add(buffer)
    }

    /// There is no more to come.
    func complete() {
        isComplete = true
        endIfHeard()
    }

    func pause() {
        isPaused = true
        player.pause()
    }

    func resume() {
        isPaused = false
        play()
    }

    func stop() {
        guard !isOver else { return }
        isOver = true
        pending = []
        player.stop()
        engine.stop()
    }

    private func play() {
        do {
            if !engine.isRunning { try engine.start() }
            player.play()
        } catch {
            Log.error("voice: can't play it louder: \(error.localizedDescription)")
            fail()
        }
    }

    private func queue(_ place: Int, _ audio: AVAudioPCMBuffer) {
        let round = round
        player.scheduleBuffer(audio, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.round == round, !self.isOver else { return }
                self.pending.removeAll { $0.place <= place }
                self.endIfHeard()
            }
        }
    }

    /// From what was left to hear.
    private func startAgain() {
        guard !isOver, count > 0 else { return }
        round += 1
        player.stop()
        for (place, audio) in pending { queue(place, audio) }
        if !isPaused { play() }
    }

    private func endIfHeard() {
        guard isComplete, pending.isEmpty, !isOver else { return }
        stop()
        onEnd()
    }

    private func fail() {
        stop()
        onFailure()
    }

    /// The same audio as the engine takes it, whichever way the voice writes it.
    private static func standard(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: buffer.format.channelCount),
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        do { try converter.convert(to: copy, from: buffer) } catch { return nil }
        return copy
    }
}
