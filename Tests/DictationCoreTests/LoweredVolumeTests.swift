import Testing
@testable import DictationCore

@Suite struct LoweredVolumeTests {
    @Test func fadesWithoutStepsAndEndsExactly() {
        let down = LoweredVolume.fade(from: 0.8, to: 0.24, steps: 20)
        #expect(down.count == 20)
        #expect(down.last == 0.24)
        #expect(zip(down, down.dropFirst()).allSatisfy { $0 > $1 })
        // Gentle at both ends.
        #expect(0.8 - down[0] < 0.01)
        #expect(down[18] - down[19] < 0.01)
        #expect(LoweredVolume.fade(from: 0.2, to: 0.5, steps: 0) == [0.5])
    }

    @Test func tellsTheUsersHandFromRounding() {
        let volume = LoweredVolume(original: 0.5, quieter: 0.34)
        #expect(!volume.wasMoved(to: volume.lowered + 0.015))
        #expect(volume.wasMoved(to: volume.lowered + 1 / 16))
        #expect(volume.wasMoved(to: 0))
    }

    @Test func knowsAVolumeLeftLow() {
        let volume = LoweredVolume(original: 0.5, quieter: 0.34)
        #expect(volume.explains(volume.lowered))
        #expect(volume.explains(0.4))
        #expect(!volume.explains(0.8))
        #expect(!volume.explains(0))
    }

    @Test func goesDownALittleAndNeverOut() {
        // What the output says is 6.5 dB below.
        #expect(LoweredVolume(original: 0.88, quieter: 0.7).lowered == 0.7)
        // One that can't tell: as on a MacBook's speakers.
        #expect(abs(LoweredVolume(original: 0.88, quieter: nil).lowered - 0.698) < 0.01)
        #expect(abs(LoweredVolume(original: 0.375, quieter: nil).lowered - 0.26) < 0.01)
        // So low already that 6.5 dB less is silence.
        #expect(LoweredVolume(original: 0.05, quieter: 0).lowered == 0.025)
        #expect(LoweredVolume(original: 0.05, quieter: nil).lowered == 0.025)
        #expect(LoweredVolume(original: 0, quieter: 0).lowered == 0)
        // One that answers nonsense, as some Bluetooth speakers do.
        for nonsense: Float in [0.5, 1, .infinity, .nan] {
            #expect(LoweredVolume(original: 0.5, quieter: nonsense) == LoweredVolume(original: 0.5, quieter: nil))
        }
        #expect(LoweredVolume(original: 0.5, quieter: nil).lowered < 0.5)
    }

    @Test func aFadeKnowsItsOwnVolumes() {
        // Down, from 0.60 to 0.57: the output says where it is, or still where it was, rounded.
        #expect(LoweredVolume.fadeExplains(0.57, lastRead: 0.6, lastSet: 0.57))
        #expect(LoweredVolume.fadeExplains(0.6, lastRead: 0.6, lastSet: 0.57))
        #expect(LoweredVolume.fadeExplains(0.5625, lastRead: 0.6, lastSet: 0.57))
        // A volume key moves it by 1/16.
        #expect(!LoweredVolume.fadeExplains(0.57 + 1 / 16, lastRead: 0.6, lastSet: 0.57))
        #expect(!LoweredVolume.fadeExplains(0.57 - 1 / 16, lastRead: 0.6, lastSet: 0.57))
        #expect(!LoweredVolume.fadeExplains(0, lastRead: 0.6, lastSet: 0.57))
        // And the same on the way up.
        #expect(LoweredVolume.fadeExplains(0.45, lastRead: 0.42, lastSet: 0.45))
        #expect(!LoweredVolume.fadeExplains(0.45 + 1 / 16, lastRead: 0.42, lastSet: 0.45))
        #expect(!LoweredVolume.fadeExplains(0.36, lastRead: 0.42, lastSet: 0.45))
    }
}
