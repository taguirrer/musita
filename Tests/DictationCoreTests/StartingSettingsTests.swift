import Foundation
import Testing
@testable import DictationCore

@Suite struct StartingSettingsTests {
    private let modest = MachineProfile(chip: "Apple M1", memoryGB: 8, performanceCores: 4)
    private let middling = MachineProfile(chip: "Apple M5", memoryGB: 16, performanceCores: 4)
    private let roomy = SpareRoom(memoryGB: 6, diskBytes: 300_000_000_000)

    private func on(_ machine: MachineProfile, _ spare: SpareRoom) -> [StartingExtra] {
        StartingExtra.allCases.filter { $0.startsOn(machine, spare) }
    }

    @Test func aMacWithRoomStartsWithTheExtras() {
        #expect(on(middling, roomy) == [.checkNames, .tellSpeakers])
    }

    @Test func aModestMacStartsWithNone() {
        #expect(on(modest, roomy).isEmpty)
    }

    @Test func littleMemoryToSpareLeavesOutTheSecondEngine() {
        #expect(on(middling, SpareRoom(memoryGB: 2, diskBytes: 300_000_000_000)) == [.tellSpeakers])
    }

    @Test func aSlowChipLeavesOutTheSecondEngine() {
        let slow = MachineProfile(chip: "Apple A18 Pro", memoryGB: 16, performanceCores: 2)
        #expect(on(slow, roomy) == [.tellSpeakers])
    }

    @Test func aFullDiskIsLeftAlone() {
        #expect(on(middling, SpareRoom(memoryGB: 6, diskBytes: 21_000_000_000)) == [.tellSpeakers])
        #expect(on(middling, SpareRoom(memoryGB: 6, diskBytes: 15_000_000_000)).isEmpty)
        #expect(on(middling, SpareRoom(memoryGB: 6, diskBytes: nil)).isEmpty)
    }

    @Test func recordingTheVoiceIsNeverOnByItself() {
        #expect(StartingExtra.learnVoice.fits(middling, roomy))
        #expect(!StartingExtra.learnVoice.startsOn(middling, roomy))
    }

    @Test func thisMacSaysWhatItHasToSpare() {
        let spare = SpareRoom.current()
        #expect(spare.memoryGB > 0 && spare.memoryGB < Double(MachineProfile.current.memoryGB))
        #expect((spare.diskBytes ?? 0) > 0)
    }
}
