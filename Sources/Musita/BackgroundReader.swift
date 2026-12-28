import Foundation

/// Reads something slow off the main thread, one reading at a time, and hands it over on the
/// main thread. Used from the main thread.
final class BackgroundReader<Value> {
    var onRead: (Value) -> Void = { _ in }

    private let read: () -> Value
    private let queue: DispatchQueue
    private var isReading = false
    /// Something changed since the reading under way began: it may be out of date already.
    private var isStale = false

    init(_ label: String, read: @escaping () -> Value) {
        self.read = read
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    /// Reads now; if a reading is under way, it is dropped and done again.
    func refresh() {
        if isReading { isStale = true } else { start() }
    }

    /// Reads, unless a reading is under way.
    func poll() {
        if !isReading { start() }
    }

    private func start() {
        isReading = true
        queue.async { [weak self, read] in
            let value = read()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReading = false
                if self.isStale {
                    self.isStale = false
                    self.start()
                } else {
                    self.onRead(value)
                }
            }
        }
    }
}
