import CryptoKit
import Foundation

/// One dictation kept to train the engines on the user's voice: the audio, what the engine
/// heard, what was pasted and the words the user then fixed by hand.
public struct VoiceSample: Codable, Equatable {
    public var id = UUID()
    public var date: Date
    public var engine: String
    /// The dictation language chosen in Settings; nil when it was detected.
    public var language: String?
    /// What the engine wrote, before clean-up and the dictionary.
    public var heard: String
    /// What was pasted.
    public var pasted: String
    /// Words the user fixed by hand in the pasted text.
    public var fixes: [Mishearing] = []
    /// `pasted` with each fix where the user made it (`EditDiff.Edits.corrected`). Nil without
    /// fixes, and in recordings of earlier versions.
    public var corrected: String?
    /// The text was still in its field when the user moved on or sent it, fixes and all: more
    /// to be trusted than one nobody is known to have looked at.
    public var reviewed: Bool?
    /// Not to be trained on: the user also replaced words in a way that isn't clearly a fix, so
    /// `text` may not be what was said, or said not to learn what they fixed in it.
    public var doubtful: Bool?
    /// Read aloud from the screen to practise a word (`Practice`): `pasted` is exactly what was said.
    public var practiced: Bool?
    /// 16 kHz mono. Kept out of the JSON: it is stored after it, as 16-bit samples.
    public var audio: [Float] = []

    enum CodingKeys: String, CodingKey { case id, date, engine, language, heard, pasted, fixes, corrected, reviewed, doubtful, practiced }

    public init(date: Date = Date(), engine: String, language: String?, heard: String, pasted: String, audio: [Float]) {
        self.date = date
        self.engine = engine
        self.language = language
        self.heard = heard
        self.pasted = pasted
        self.audio = audio
    }

    /// What was said, as best known: the pasted text with the user's fixes put in.
    public var text: String {
        if let corrected { return corrected }
        // Where each fix was made isn't known: the first place it fits.
        var text = pasted
        for fix in fixes {
            guard let range = Self.wholeWords(fix.heard, in: text) else { continue }
            text.replaceSubrange(range, with: fix.meant)
        }
        return text
    }

    /// `words` in `text`, not as part of a longer word.
    private static func wholeWords(_ words: String, in text: String) -> Range<String.Index>? {
        var from = text.startIndex
        while let range = text.range(of: words, range: from..<text.endIndex) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if !(before?.isLetter ?? false || before?.isNumber ?? false), !(after?.isLetter ?? false || after?.isNumber ?? false) {
                return range
            }
            from = range.upperBound
        }
        return nil
    }
}

/// Dictations kept for training, one file each, encrypted with a key that lives elsewhere
/// (the app keeps it in the Keychain). Files are only readable by this user, are left out of
/// backups, and are deleted after `maxAge` or, oldest first, when they take more than
/// `maxBytes`.
///
/// A file is AES-GCM (nonce, ciphertext, tag) over: "SVS1", the length of the JSON as a
/// 32-bit little-endian number, the JSON, then the audio as 16-bit little-endian samples.
public struct VoiceStore {
    public struct Usage: Equatable {
        public var count = 0
        public var bytes = 0

        public init(count: Int = 0, bytes: Int = 0) {
            self.count = count
            self.bytes = bytes
        }

        /// Minutes of audio, from the size: 16-bit samples at 16 kHz.
        public var minutes: Double { Double(bytes) / 32_000 / 60 }
    }

    public enum Failure: Error { case notAVoiceFile }

    public static let sampleRate = 16_000
    public static let defaultMaxAge: TimeInterval = 14 * 86_400
    public static let defaultMaxBytes = 2_000_000_000
    private static let magic = Data("SVS1".utf8)
    private static let suffix = "voice"

    public let folder: URL
    public var maxAge: TimeInterval
    public var maxBytes: Int

    public init(folder: URL, maxAge: TimeInterval = defaultMaxAge, maxBytes: Int = defaultMaxBytes) {
        self.folder = folder
        self.maxAge = maxAge
        self.maxBytes = maxBytes
    }

    /// A new random key, to keep somewhere safe.
    public static func newKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    public func save(_ sample: VoiceSample, key: SymmetricKey) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var folder = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try encoder.encode(sample)
        var plain = Self.magic
        withUnsafeBytes(of: UInt32(json.count).littleEndian) { plain.append(contentsOf: $0) }
        plain.append(json)
        let pcm = sample.audio.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
        pcm.withUnsafeBytes { plain.append(contentsOf: $0) }
        let sealed = try AES.GCM.seal(plain, using: key)
        let url = url(for: sample.id)
        try sealed.combined!.write(to: url, options: .atomic)
        // Dated by the dictation, so adding the fixes later doesn't make it last longer.
        try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: sample.date], ofItemAtPath: url.path)
    }

    /// Adds what the user fixed to a dictation kept before. Nothing happens if it is gone.
    public func review(_ id: UUID, fixes: [Mishearing], corrected: String? = nil, doubtful: Bool = false,
                       key: SymmetricKey) throws {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var sample = try load(url, key: key)
        sample.fixes = fixes
        sample.corrected = corrected
        sample.reviewed = true
        sample.doubtful = doubtful ? true : nil
        try save(sample, key: key)
    }

    /// Keeps dictations out of training: the user said not to learn what was fixed in them.
    public func exclude(_ ids: [UUID], key: SymmetricKey) throws {
        for id in ids where FileManager.default.fileExists(atPath: url(for: id).path) {
            var sample = try load(url(for: id), key: key)
            sample.doubtful = true
            try save(sample, key: key)
        }
    }

    private func url(for id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).\(Self.suffix)") }

    public func load(_ url: URL, key: SymmetricKey) throws -> VoiceSample {
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: Data(contentsOf: url)), using: key)
        guard plain.count >= 8, plain.prefix(4) == Self.magic else { throw Failure.notAVoiceFile }
        let length = plain.subdata(in: 4..<8).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard plain.count >= 8 + length else { throw Failure.notAVoiceFile }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var sample = try decoder.decode(VoiceSample.self, from: plain.subdata(in: 8..<(8 + length)))
        sample.audio = plain.subdata(in: (8 + length)..<plain.count).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32767 }
        }
        return sample
    }

    /// The kept dictations, oldest first.
    public func files() -> [(url: URL, date: Date, bytes: Int)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return urls.filter { $0.pathExtension == Self.suffix }.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        .sorted { $0.date < $1.date }
    }

    /// Which dictations are still kept.
    public func ids() -> Set<UUID> {
        Set(files().compactMap { UUID(uuidString: $0.url.deletingPathExtension().lastPathComponent) })
    }

    public func usage() -> Usage {
        files().reduce(into: Usage()) { usage, file in
            usage.count += 1
            usage.bytes += file.bytes
        }
    }

    /// Deletes what is too old, then the oldest until the rest fits.
    public func prune(now: Date = Date()) {
        var kept = files()
        for file in kept where now.timeIntervalSince(file.date) > maxAge { try? FileManager.default.removeItem(at: file.url) }
        kept.removeAll { now.timeIntervalSince($0.date) > maxAge }
        var total = kept.reduce(0) { $0 + $1.bytes }
        for file in kept where total > maxBytes {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.bytes
        }
    }

    public func deleteAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}

extension VoiceStore {
    /// Deletes these dictations: the model has learned from them.
    public func delete(_ ids: [UUID]) {
        for id in ids { try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id.uuidString).voice")) }
    }
}
