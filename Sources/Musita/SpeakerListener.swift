import DictationCore
import Engines
import Foundation

/// Tells the people in a meeting apart while it is recorded (`SpeakerEngine`). The model is in
/// memory for as long as the meeting. If anything fails the meeting goes on without it, and its
/// transcript is the one there would be with this off. Main queue only.
final class SpeakerListener {
    typealias Turns = [CallTranscript.Side: [SpeakerTurn]]

    /// Its own queue: the engine that transcribes doesn't wait for it.
    let slot = EngineSlot(label: "musita.speakers")
    private var isOn = false

    /// On the slot's queue only.
    private var engine: SpeakerEngine?
    private var streams: [CallTranscript.Side: SpeakerEngine.Stream] = [:]
    private var spent = 0.0

    /// How long a meeting that has ended waits to know who spoke. It has been listening all
    /// along, so only the end is left, or a first load, which takes some seconds.
    private static let patience = 20.0

    /// Starts to listen to a meeting, if the user wants its people told apart.
    /// - Returns: whether it does.
    func begin() -> Bool {
        guard Settings.tellSpeakers, let model = EngineLocator.speakerModel() else { return false }
        isOn = true
        let engine = SpeakerEngine(model: model, logURL: Log.engineURL)
        slot.async { self.forget() }
        slot.hold(engine) { result in
            switch result {
            case let .success(seconds):
                self.engine = engine
                Log.write(String(format: "speakers: loaded in %.1f s", seconds))
            case let .failure(error): Log.error("speakers: \(error.localizedDescription)")
            }
        }
        return true
    }

    /// Hears what comes next of one side, which starts at `seconds` in the recording.
    func hear(_ samples: [Float], from side: CallTranscript.Side, at seconds: Double) {
        guard isOn else { return }
        slot.async {
            guard let engine = self.engine else { return }
            let started = Date()
            do {
                let stream = try self.streams[side] ?? engine.stream()
                self.streams[side] = stream
                try stream.hear(samples, at: seconds)
            } catch {
                Log.error("speakers: \(error.localizedDescription)")
                self.forget()
            }
            self.spent += Date().timeIntervalSince(started)
        }
    }

    /// The meeting is over: calls `then` with who spoke when on each side, or with nothing if
    /// that isn't known, and lets go of the model.
    func finish(then: @escaping (Turns) -> Void) {
        guard isOn else { return then([:]) }
        isOn = false
        var pending: ((Turns) -> Void)? = then
        let go = { (turns: Turns) in
            let next = pending
            pending = nil
            next?(turns)
        }
        slot.async {
            var turns: Turns = [:]
            for (side, stream) in self.streams {
                do { turns[side] = try stream.finish() } catch { Log.error("speakers: \(error.localizedDescription)") }
            }
            if self.engine != nil {
                let people = turns.values.map { Set($0.map(\.speaker)).count }.map(String.init).joined(separator: " + ")
                Log.write(String(format: "speakers: %@ voices, %.1f s of work", people.isEmpty ? "no" : people, self.spent))
            }
            self.forget()
            DispatchQueue.main.async { go(turns) }
        }
        slot.unload()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) {
            if pending != nil { Log.write("speakers: not waited for") }
            go([:])
        }
    }

    /// The meeting was dropped.
    func drop() {
        guard isOn else { return }
        isOn = false
        slot.async { self.forget() }
        slot.unload()
    }

    private func forget() {
        engine = nil
        streams = [:]
        spent = 0
    }
}
