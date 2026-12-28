import Foundation

/// The one engine loaded for a purpose (the dictations, the live preview) and the queue all its
/// work runs on, one thing at a time. The slot holds the engine from the moment it is loaded,
/// so it can be let go of whoever else knows about it, also when the app quits half way
/// through a load.
///
/// ggml aborts the process if it exits with a model still on the GPU, so quitting has to let go
/// of every engine first: see `close`.
public final class EngineSlot {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var isClosed = false
    private let closing = DispatchGroup()
    /// On `queue` only.
    private var loaded: LocalModel?

    public init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    /// Does `work` once what was asked before is done. Nothing starts after `close`.
    public func async(_ work: @escaping () -> Void) {
        queue.async { if !self.closed { work() } }
    }

    /// Unloads the engine and puts in the one `make` returns, not loaded yet. Afterwards calls
    /// `then`, on the slot's queue, with the engine and the seconds it took to load.
    public func load(_ make: @escaping () throws -> Transcriber, then: @escaping (Result<(engine: Transcriber, seconds: Double), Error>) -> Void) {
        async {
            self.letGo()
            let started = Date()
            then(Result {
                let engine = try make()
                try engine.load()
                self.loaded = engine
                return (engine, Date().timeIntervalSince(started))
            })
        }
    }

    /// The same with a model that doesn't transcribe. `then` gets the seconds it took to load.
    public func hold(_ model: LocalModel, then: @escaping (Result<Double, Error>) -> Void) {
        async {
            self.letGo()
            let started = Date()
            then(Result {
                try model.load()
                self.loaded = model
                return Date().timeIntervalSince(started)
            })
        }
    }

    /// Unloads the engine, once what was asked before is done.
    public func unload() {
        async { self.letGo() }
    }

    /// For quitting: drops the work that hasn't started and unloads the engine as soon as the
    /// work under way is done with it. `wait` says whether that has happened.
    public func close() {
        lock.withLock { isClosed = true }
        queue.async(group: closing) { self.letGo() }
    }

    /// Whether the engine is gone by `deadline`. If not, something is still using it.
    public func wait(until deadline: DispatchTime) -> Bool {
        closing.wait(timeout: deadline) == .success
    }

    private var closed: Bool { lock.withLock { isClosed } }

    private func letGo() {
        loaded?.unload()
        loaded = nil
    }
}
