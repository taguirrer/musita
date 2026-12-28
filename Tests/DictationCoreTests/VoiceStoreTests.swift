import CryptoKit
import Foundation
import Testing
@testable import DictationCore

@Suite struct VoiceStoreTests {
    private func temporaryStore(maxAge: TimeInterval = VoiceStore.defaultMaxAge, maxBytes: Int = VoiceStore.defaultMaxBytes) -> VoiceStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString)")
        return VoiceStore(folder: folder, maxAge: maxAge, maxBytes: maxBytes)
    }

    private func sample(seconds: Double = 0.5) -> VoiceSample {
        let audio = (0..<Int(seconds * 16_000)).map { Float(sin(Double($0) / 10)) * 0.5 }
        var sample = VoiceSample(engine: "Cohere Transcribe", language: "es", heard: "le dije a matías que venga",
                                 pasted: "Le dije a Matías que venga.", audio: audio)
        sample.fixes = [Mishearing(heard: "Matías", meant: "Mathieu")]
        return sample
    }

    @Test func keepsWhatWasSaidAndHeard() throws {
        let store = temporaryStore()
        defer { store.deleteAll() }
        let key = VoiceStore.newKey(), original = sample()
        try store.save(original, key: key)
        let files = store.files()
        #expect(files.count == 1)
        let loaded = try store.load(files[0].url, key: key)
        #expect(loaded.id == original.id)
        #expect(loaded.heard == original.heard)
        #expect(loaded.fixes == original.fixes)
        #expect(loaded.text == "Le dije a Mathieu que venga.")
        #expect(loaded.audio.count == original.audio.count)
        #expect(zip(loaded.audio, original.audio).allSatisfy { abs($0 - $1) < 0.0001 })
    }

    @Test func isUnreadableWithoutTheKey() throws {
        let store = temporaryStore()
        defer { store.deleteAll() }
        try store.save(sample(), key: VoiceStore.newKey())
        let url = store.files()[0].url
        #expect(throws: (any Error).self) { try store.load(url, key: VoiceStore.newKey()) }
        // Nothing of the text is in the file as written.
        let bytes = try Data(contentsOf: url)
        #expect(bytes.range(of: Data("Matías".utf8)) == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func forgetsOldAndOverflowingRecordings() throws {
        let store = temporaryStore(maxAge: 3600)
        defer { store.deleteAll() }
        let key = VoiceStore.newKey()
        for _ in 0..<3 { try store.save(sample(), key: key) }
        store.prune(now: Date().addingTimeInterval(1800))
        #expect(store.usage().count == 3)
        store.prune(now: Date().addingTimeInterval(7200))
        #expect(store.usage().count == 0)

        let small = temporaryStore(maxBytes: 40_000)  // a little over two half-second files
        defer { small.deleteAll() }
        for _ in 0..<4 { try small.save(sample(), key: key) }
        small.prune()
        #expect(small.usage().count == 2)
    }

    @Test func addsTheFixesLaterWithoutKeepingItLonger() throws {
        let store = temporaryStore(maxAge: 3600)
        defer { store.deleteAll() }
        let key = VoiceStore.newKey()
        var old = sample()
        old.fixes = []
        old.date = Date(timeIntervalSinceNow: -1800)
        try store.save(old, key: key)
        #expect(try store.load(store.files()[0].url, key: key).reviewed == nil)
        let fixes = [Mishearing(heard: "Matías", meant: "Mathieu")]
        try store.review(old.id, fixes: fixes, key: key)
        let loaded = try store.load(store.files()[0].url, key: key)
        #expect(loaded.fixes == fixes && loaded.reviewed == true && loaded.audio.count == old.audio.count)
        store.prune(now: Date().addingTimeInterval(2400))
        #expect(store.files().isEmpty)
        // One deleted meanwhile stays deleted.
        try store.review(old.id, fixes: fixes, key: key)
        #expect(store.files().isEmpty)
    }

    @Test func keepsEachFixWhereItWasMade() throws {
        let store = temporaryStore()
        defer { store.deleteAll() }
        let key = VoiceStore.newKey(), sent = "Matías llama a Mathieu y a Mathieu"
        let original = VoiceSample(engine: "", language: nil, heard: "", pasted: "Matías llama a Matías y a Matías", audio: [])
        try store.save(original, key: key)
        let edits = EditDiff.edits(pasted: original.pasted, edited: sent)
        try store.review(original.id, fixes: edits.corrections, corrected: edits.corrected, key: key)
        #expect(try store.load(store.files()[0].url, key: key).text == sent)
    }

    @Test func marksTheOnesNotToTrainOn() throws {
        let store = temporaryStore()
        defer { store.deleteAll() }
        let key = VoiceStore.newKey(), original = sample()
        try store.save(original, key: key)
        try store.review(original.id, fixes: [], doubtful: true, key: key)
        #expect(try store.load(store.files()[0].url, key: key).doubtful == true)
        try store.review(original.id, fixes: [], key: key)
        #expect(try store.load(store.files()[0].url, key: key).doubtful == nil)
    }

    @Test func leavesOutWhatTheUserSaidNotToLearn() throws {
        let store = temporaryStore()
        defer { store.deleteAll() }
        let key = VoiceStore.newKey(), wanted = sample(), unwanted = sample()
        for sample in [wanted, unwanted] { try store.save(sample, key: key) }
        #expect(store.ids() == [wanted.id, unwanted.id])
        try store.exclude([unwanted.id, UUID()], key: key)  // one deleted meanwhile is no error
        #expect(store.ids() == [wanted.id, unwanted.id])
        for file in store.files() {
            let loaded = try store.load(file.url, key: key)
            #expect(loaded.doubtful == (loaded.id == unwanted.id ? true : nil))
        }
    }

    @Test func putsFixesInWholeWordsOnly() {
        var sample = VoiceSample(engine: "", language: nil, heard: "", pasted: "Tanoz y Tanozzo están en charge bee.", audio: [])
        sample.fixes = [Mishearing(heard: "Tanoz", meant: "Tanot"), Mishearing(heard: "charge bee", meant: "Chargebee")]
        #expect(sample.text == "Tanot y Tanozzo están en Chargebee.")
    }
}
