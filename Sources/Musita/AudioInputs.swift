import AVFoundation
import CoreAudio
import Foundation

/// A device that can record: the built-in microphone, a headset, an audio interface.
struct AudioInput: Identifiable, Hashable {
    /// Stable across restarts and reconnections, unlike the numeric device ID.
    let uid: String
    let name: String
    /// Opening a Bluetooth headset's microphone switches it to its call mode, which makes
    /// whatever it is playing sound worse.
    var isBluetooth = false
    /// An iPhone near the Mac, offered by macOS as a microphone. Opening it takes the phone over
    /// and can take seconds.
    var isPhone = false
    var id: String { uid }
}

enum AudioInputs {
    static func all() -> [AudioInput] {
        devices().compactMap { device in
            guard hasInput(device), let uid = string(device, kAudioDevicePropertyDeviceUID), !uid.hasPrefix(CallRecorder.deviceUID),
                  let name = string(device, kAudioObjectPropertyName) else { return nil }
            return AudioInput(uid: uid, name: name, isBluetooth: isBluetooth(device), isPhone: isPhone(device))
        }
    }

    /// The device with this UID, if it is connected.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        devices().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    /// The device's UID, input or output.
    static func uid(of device: AudioDeviceID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }

    private static func devices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func isBluetooth(_ device: AudioDeviceID) -> Bool {
        let transport = transport(of: device)
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func isPhone(_ device: AudioDeviceID) -> Bool {
        let transport = transport(of: device)
        return transport == kAudioDeviceTransportTypeContinuityCaptureWired || transport == kAudioDeviceTransportTypeContinuityCaptureWireless
    }

    private static func transport(of device: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else { return nil }
        return transport
    }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    static func string(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

extension AudioInputs {
    /// RMS under which a microphone gives nothing at all (about -90 dBFS). A working microphone
    /// in a silent room stays well above it; a muted, unplugged or blocked one sits at or near 0.
    static let deadLevel: Float = 0.000_03

    /// The system's default input, if there is one.
    static func defaultInput(among inputs: [AudioInput] = all()) -> AudioInput? {
        guard let uid = defaultInputID().flatMap(uid(of:)) else { return nil }
        return inputs.first { $0.uid == uid }
    }

    static func defaultInputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return nil }
        return device
    }

    /// The format a device's first input stream delivers its audio in.
    static func inputFormat(of device: AudioDeviceID) -> AVAudioFormat? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr, let stream = streams.first else { return nil }
        address = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        var description = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &description) == noErr,
              description.mSampleRate > 0, description.mChannelsPerFrame > 0 else { return nil }
        return AVAudioFormat(streamDescription: &description)
    }

    /// The microphone a dictation records from: the chosen one if it is connected, else the default.
    static func current(preferring uid: String?) -> AudioInput? {
        if let uid, let chosen = all().first(where: { $0.uid == uid }) { return chosen }
        return defaultInput()
    }
}
