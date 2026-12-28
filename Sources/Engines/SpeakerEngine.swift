import CTranscribe
import DictationCore
import Foundation

/// Tells who speaks when, through transcribe.cpp: Nemotron 3 Diarization, for up to 8 people.
/// It knows nobody: it only says that this voice is the same as that one, within one recording,
/// and nothing about the voices outlives it.
///
/// Audio goes in as it is recorded, so none has to be kept. Used from one queue, never
/// concurrently.
public final class SpeakerEngine: LocalModel {
    /// One recording, being listened to.
    public final class Stream {
        private var session: OpaquePointer?
        /// Where the audio starts, in seconds of the recording's clock.
        private var offset: Double?

        fileprivate init(_ session: OpaquePointer?) { self.session = session }

        /// - Parameter seconds: when `samples` starts. Each stretch follows on from the last one.
        public func hear(_ samples: [Float], at seconds: Double) throws {
            guard !samples.isEmpty else { return }
            if offset == nil { offset = seconds }
            try SpeakerEngine.check(transcribe_diarize_stream_feed(session, samples, Int32(samples.count)))
        }

        /// Ends the recording and says who spoke when in it, in order.
        public func finish() throws -> [SpeakerTurn] {
            guard let offset else { return [] }
            try SpeakerEngine.check(transcribe_diarize_stream_flush(session))
            return (0..<transcribe_diarize_n_segments(session)).compactMap { index in
                var segment = transcribe_speaker_segment()
                transcribe_speaker_segment_init(&segment)
                guard transcribe_diarize_get_segment(session, index, &segment) == TRANSCRIBE_OK else { return nil }
                return SpeakerTurn(speaker: Int(segment.speaker_id), start: offset + Double(segment.t0_ms) / 1000,
                                   end: offset + Double(segment.t1_ms) / 1000)
            }.sorted { $0.start < $1.start }
        }

        fileprivate func close() {
            transcribe_diarize_session_free(session)
            session = nil
        }
    }

    private let modelURL: URL
    private let logURL: URL
    private var model: OpaquePointer?
    private var streams: [Stream] = []

    public init(model: URL, logURL: URL) {
        modelURL = model
        self.logURL = logURL
    }

    deinit { unload() }

    public func load() throws {
        guard model == nil else { return }
        EngineLog.join(logURL)
        var parameters = transcribe_model_load_params()
        transcribe_model_load_params_init(&parameters)
        try Self.check(transcribe_model_load_file(modelURL.path, &parameters, &model))
    }

    /// Starts to listen to a recording. Good until `unload`.
    public func stream() throws -> Stream {
        var session: OpaquePointer?
        try Self.check(transcribe_diarize_session_init(model, nil, &session))
        let stream = Stream(session)
        streams.append(stream)
        try Self.check(transcribe_diarize_stream_begin(session, nil))
        return stream
    }

    public func unload() {
        // The model has to outlive its sessions.
        streams.forEach { $0.close() }
        streams = []
        if let model { transcribe_model_free(model) }
        model = nil
    }

    fileprivate static func check(_ status: transcribe_status) throws {
        guard status != TRANSCRIBE_OK else { return }
        let reason = transcribe_status_string(Int32(status.rawValue)).map { String(cString: $0) } ?? "\(status.rawValue)"
        EngineLog.write("speakers: \(reason)\n")
        throw EngineError(tr("no se pudo distinguir a las personas: \(reason)", "couldn't tell the people apart: \(reason)"))
    }
}
