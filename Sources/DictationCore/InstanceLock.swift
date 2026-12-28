import Foundation

/// Lets only one copy of the app run: the first takes the lock, the next find it taken. It is
/// the system's lock on an open file, so it goes with the process however that ends, and a
/// crash never leaves the app unable to open.
public final class InstanceLock {
    private let descriptor: Int32

    /// Nil if another copy holds it. If the file can't be opened at all there is nothing to
    /// tell copies apart with, and the app is better open twice than not at all.
    public init?(at url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Closed on exec, or a helper process outliving the app would keep the lock.
        descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            close(descriptor)
            return nil
        }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }
}
