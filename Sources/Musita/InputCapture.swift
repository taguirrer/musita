import AVFoundation
import CoreAudio
import DictationCore

/// One input device opened for recording, its first stream converted to 16 kHz mono: a
/// microphone, or the device `CallRecorder` hears a call through.
final class InputCapture {
    private let device: AudioDeviceID
    private let deliver: ([Float], UInt64) -> Void
    /// Everything below is touched only on this queue: the device's audio and the changes
    /// to its format both arrive here.
    private let queue = DispatchQueue(label: "musita.recorder")
    private var procID: AudioDeviceIOProcID?
    /// Read again after the device changes format, which a Bluetooth headset does as its
    /// microphone opens.
    private var format: AVAudioFormat?
    private var resampler: Resampler?
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    /// - Parameter deliver: gets the audio and the host time it was heard at, on a queue of its own.
    init(device: AudioDeviceID, deliver: @escaping ([Float], UInt64) -> Void) {
        self.device = device
        self.deliver = deliver
    }

    /// Starts recording; returns why it couldn't.
    func start() -> String? {
        for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyStreamConfiguration] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.format = nil }
            if AudioObjectAddPropertyListenerBlock(device, &address, queue, listener) == noErr {
                listeners.append((address, listener))
            }
        }
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, queue) { [weak self] now, input, time, _, _ in
            let heard = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : now.pointee.mHostTime
            self?.receive(input, at: heard)
        }
        guard status == noErr, let procID else {
            removeListeners()
            return "can't attach to the device (\(status))"
        }
        self.procID = procID
        let started = AudioDeviceStart(device, procID)
        guard started == noErr else {
            stop()
            return "the device won't start (\(started))"
        }
        return nil
    }

    func stop() {
        if let procID {
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
            self.procID = nil
        }
        removeListeners()
        // The last buffer may still be on its way through the queue.
        queue.sync {}
    }

    private func removeListeners() {
        for (address, listener) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(device, &address, queue, listener)
        }
        listeners = []
    }

    private func receive(_ input: UnsafePointer<AudioBufferList>, at time: UInt64) {
        if format == nil {
            format = AudioInputs.inputFormat(of: device)
            resampler = format.flatMap(Resampler.init(from:))
        }
        guard let format, let resampler, let buffer = Self.copy(input, as: format) else { return }
        let converted = resampler.convert(buffer)
        if !converted.isEmpty { deliver(converted, time) }
    }

    /// The device's first stream, which is where its microphone is, as a buffer of `format`.
    private static func copy(_ input: UnsafePointer<AudioBufferList>, as format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        guard let first = source.first, bytesPerFrame > 0 else { return nil }
        let frames = Int(first.mDataByteSize) / bytesPerFrame
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        let target = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        // Interleaved: one buffer for the stream. Not: one per channel, all from this stream.
        guard source.count >= target.count else { return nil }
        for index in 0..<target.count {
            guard let from = source[index].mData, let to = target[index].mData else { return nil }
            memcpy(to, from, min(Int(source[index].mDataByteSize), Int(target[index].mDataByteSize)))
        }
        return buffer
    }
}
