import DictationCore
import Engines
import Foundation

/// The Whisper model `NameCheck` asks about names, in memory only while it is of use: loaded at
/// the first doubt and let go of when none has come up for a while. It takes about 2 GB.
/// Main queue only.
final class NameListener {
    let slot = EngineSlot(label: "musita.names")
    /// The model loaded, or on its way.
    private var model: URL?
    /// On the slot's queue only.
    private var engine: Transcriber?
    private var use = 0

    private static let idleSeconds = 600.0

    /// What Whisper hears in `samples` when told to expect `names`, or nil if it can't say.
    /// `then` is called on the main queue.
    func hear(_ samples: [Float], names: [String], language: String?, then: @escaping (String?) -> Void) {
        guard let wanted = EngineLocator.namesModel() else { return then(nil) }
        load(wanted)
        slot.async {
            let text = try? self.engine?.transcribe(samples, language: language, vocabulary: names)
            DispatchQueue.main.async { then(text) }
        }
        use += 1
        let latest = use
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleSeconds) { [weak self] in
            guard let self, self.use == latest else { return }
            self.unload()
        }
    }

    func unload() {
        guard model != nil else { return }
        model = nil
        slot.async { self.engine = nil }
        slot.unload()
        Log.write("names: Whisper let go")
    }

    private func load(_ wanted: URL) {
        guard wanted != model else { return }
        model = wanted
        slot.async { self.engine = nil }
        slot.load({ WhisperEngine(model: wanted, vadModel: EngineLocator.vadModel()) }) { result in
            switch result {
            case let .success((loaded, seconds)):
                self.engine = loaded
                Log.write(String(format: "names: %@ loaded in %.1f s", loaded.name, seconds))
            case let .failure(error):
                Log.error("names: \(error.localizedDescription)")
                DispatchQueue.main.async { if self.model == wanted { self.model = nil } }  // try again next time
            }
        }
    }
}
