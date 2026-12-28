import DictationCore
import Foundation
import whisper

/// Tells a voice from any other sound, with Silero's voice-activity model through whisper.cpp:
/// under a megabyte, on the CPU, about 25 ms for a dictation. One caller at a time.
public final class VoiceDetector {
    private let context: OpaquePointer

    /// nil when the model can't be read.
    public init?(model: URL) {
        whisper_log_set({ _, _, _ in }, nil)
        var parameters = whisper_vad_default_context_params()
        parameters.n_threads = 2
        parameters.use_gpu = false
        guard let context = whisper_vad_init_from_file_with_params(model.path, parameters) else { return nil }
        self.context = context
    }

    deinit { whisper_vad_free(context) }

    /// The detector, if its model is on this Mac.
    public static func installed() -> VoiceDetector? { EngineLocator.vadModel().flatMap(VoiceDetector.init(model:)) }

    /// Whether someone may be talking in `samples` (16 kHz mono). If the model fails, they may.
    public func mayHoldVoice(_ samples: [Float]) -> Bool {
        Audio.mayHoldVoice(samples, certainties: certainties)
    }

    /// How sure the model is that someone is talking, from 0 to 1, for each 32 ms.
    private func certainties(_ samples: [Float]) -> [Float]? {
        guard whisper_vad_detect_speech(context, samples, Int32(samples.count)),
              let values = whisper_vad_probs(context) else { return nil }
        return Array(UnsafeBufferPointer(start: values, count: Int(whisper_vad_n_probs(context))))
    }
}
