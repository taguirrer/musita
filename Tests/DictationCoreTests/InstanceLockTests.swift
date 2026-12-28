import Foundation
import Testing
@testable import DictationCore

@Suite struct InstanceLockTests {
    @Test func onlyOneAtATime() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(".running")
        var first = InstanceLock(at: url)
        #expect(first != nil)
        #expect(InstanceLock(at: url) == nil)
        // The one turned away doesn't take the lock with it.
        #expect(InstanceLock(at: url) == nil)
        first = nil
        #expect(InstanceLock(at: url) != nil)
    }

    @Test func opensAnywayWithoutAFileToLock() {
        #expect(InstanceLock(at: URL(fileURLWithPath: "/dev/null/nowhere/.running")) != nil)
    }
}
