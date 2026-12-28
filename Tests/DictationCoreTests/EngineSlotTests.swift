import Foundation
import Testing
@testable import DictationCore

/// An engine that only keeps count: how many are in memory, and whether one was let go of while
/// it was working.
private final class FakeEngine: Transcriber {
    final class Memory {
        private let lock = NSLock()
        private var held = 0
        private var most = 0
        var loaded: Int { lock.withLock { held } }
        var mostAtOnce: Int { lock.withLock { most } }
        func add(_ change: Int) {
            lock.withLock {
                held += change
                most = max(most, held)
            }
        }
    }

    let name = "Fake"
    let usesVocabulary = false
    private let memory: Memory
    private let onLoad: () throws -> Void

    init(_ memory: Memory, onLoad: @escaping () throws -> Void = {}) {
        self.memory = memory
        self.onLoad = onLoad
    }

    func load() throws {
        try onLoad()
        memory.add(1)
    }

    func hear(_ samples: [Float], language: String?, vocabulary: [String], timings: Bool) throws -> Heard { Heard(text: "") }
    func unload() { memory.add(-1) }
}

@Suite struct EngineSlotTests {
    private let memory = FakeEngine.Memory()
    private let slot = EngineSlot(label: "test")

    private func finishQueue() {
        let done = DispatchSemaphore(value: 0)
        slot.async { done.signal() }
        #expect(done.wait(timeout: .now() + 5) == .success)
    }

    @Test func loadingAnotherLetsGoOfTheFirst() {
        slot.load({ FakeEngine(self.memory) }) { _ in }
        slot.load({ FakeEngine(self.memory) }) { _ in }
        finishQueue()
        #expect(memory.loaded == 1)
        #expect(memory.mostAtOnce == 1)
        slot.unload()
        finishQueue()
        #expect(memory.loaded == 0)
    }

    @Test func holdsAModelThatDoesNotTranscribe() {
        slot.hold(FakeEngine(memory)) { _ in }
        slot.hold(FakeEngine(memory)) { _ in }
        finishQueue()
        #expect(memory.loaded == 1)
        #expect(memory.mostAtOnce == 1)
        #expect(closeAndWait(5))
        #expect(memory.loaded == 0)
    }

    @Test func aFailedLoadIsReportedAndLeavesNothing() {
        let failed = DispatchSemaphore(value: 0)
        slot.load({ FakeEngine(self.memory) { throw EngineError("no") } }) { result in
            if case .failure = result { failed.signal() }
        }
        #expect(failed.wait(timeout: .now() + 5) == .success)
        #expect(closeAndWait(5))
        #expect(memory.loaded == 0)
    }

    @Test func closingLetsGoOfTheEngine() {
        slot.load({ FakeEngine(self.memory) }) { _ in }
        finishQueue()
        #expect(closeAndWait(5))
        #expect(memory.loaded == 0)
    }

    /// Nobody has been told of the engine yet, and it is let go of all the same.
    @Test func closingWhileLoadingWaitsForTheLoadAndLetsGo() {
        let loading = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
        slot.load({ FakeEngine(self.memory) { loading.signal(); goOn.wait() } }) { _ in }
        loading.wait()
        #expect(!closeAndWait(0.05), "still loading")
        goOn.signal()
        #expect(slot.wait(until: .now() + 5))
        #expect(memory.mostAtOnce == 1)
        #expect(memory.loaded == 0)
    }

    @Test func nothingStartsAfterClosing() {
        let working = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
        slot.async { working.signal(); goOn.wait() }
        working.wait()
        var ran = false
        slot.async { ran = true }
        slot.load({ FakeEngine(self.memory) }) { _ in ran = true }
        slot.close()
        goOn.signal()
        #expect(slot.wait(until: .now() + 5))
        #expect(!ran)
        #expect(memory.mostAtOnce == 0)
    }

    private func closeAndWait(_ seconds: Double) -> Bool {
        slot.close()
        return slot.wait(until: .now() + seconds)
    }
}
