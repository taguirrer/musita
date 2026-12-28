import Foundation
import Testing
@testable import DictationCore

@Suite struct BackupsTests {
    /// A folder of its own, with the history's place in it.
    private func temporaryHistory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("History.json")
    }

    private func dictation(_ text: String, daysAgo: Double = 0) -> Dictation {
        Dictation(date: Date().addingTimeInterval(-daysAgo * 86_400), text: text, audioSeconds: 1, engine: "e")
    }

    private func texts(_ url: URL) -> [String] {
        let items = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [[String: Any]]
        return items?.compactMap { $0["text"] as? String } ?? []
    }

    @Test func keepsTheLastFewCopies() throws {
        let url = try temporaryHistory()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let backups = Backups(beside: url)
        for number in 1...5 {
            try Data("[\(number)]".utf8).write(to: url)
            try backups.save([url, url.appendingPathExtension("missing")], as: .update, now: Date(timeIntervalSince1970: Double(number)))
        }
        let kept = try backups.copies(of: "History.json").map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(kept == ["[5]", "[4]", "[3]"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.folder.path).count == 3)
        let mode = try FileManager.default.attributesOfItem(atPath: backups.copies(of: "History.json")[0].path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func keepsWhatCanBeReadOfADamagedHistory() throws {
        let url = try temporaryHistory()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let good = HistoryStore(url: url)
        good.add(dictation("one"))
        good.add(dictation("two"))
        var items = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        items[0]["audioSeconds"] = "not a number"
        let damaged = try JSONSerialization.data(withJSONObject: items)
        try damaged.write(to: url)

        let store = HistoryStore(url: url)
        #expect(store.items.map(\.text) == ["one"])
        store.add(dictation("three"))
        #expect(texts(url) == ["three", "one"])
        let copies = Backups(beside: url).copies(of: "History.json", .damaged)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == damaged)
    }

    @Test func goesBackToTheLastCopyWhenNothingCanBeRead() throws {
        let url = try temporaryHistory()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        HistoryStore(url: url).add(dictation("saved"))
        try Backups(beside: url).save([url], as: .update)
        try Data().write(to: url)
        #expect(HistoryStore(url: url).items.map(\.text) == ["saved"])
        // Reading the same damaged file again doesn't pile up copies.
        _ = HistoryStore(url: url)
        #expect(Backups(beside: url).copies(of: "History.json", .damaged).count == 1)
    }

    @Test func deletingReachesTheCopies() throws {
        let url = try temporaryHistory()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(url: url)
        store.add(dictation("keep"))
        store.add(dictation("secret"))
        let backups = Backups(beside: url)
        try backups.save([url], as: .update)
        store.remove(id: store.items[0].id)
        #expect(texts(backups.copies(of: "History.json")[0]) == ["keep"])
        store.clear()
        #expect(backups.copies(of: "History.json").isEmpty)
    }

    @Test func aCopyTooDamagedToEditGoesWholeIfItHoldsTheItem() throws {
        let url = try temporaryHistory()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let backups = Backups(beside: url), id = UUID()
        try Data("[{\"id\":\"\(id.uuidString)\",\"text\":\"secr".utf8).write(to: url)
        try backups.save([url], as: .damaged)
        backups.forget(id: UUID(), in: "History.json")
        #expect(backups.copies(of: "History.json").count == 1)
        backups.forget(id: id, in: "History.json")
        #expect(backups.copies(of: "History.json").isEmpty)
    }

    @Test func copiesOutliveNoRetention() throws {
        let url = try temporaryHistory()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(url: url)
        store.add(dictation("old", daysAgo: 2))
        store.add(dictation("new"))
        let backups = Backups(beside: url)
        try backups.save([url], as: .update)
        #expect(store.losses(changingTo: .month) == 0)
        #expect(store.losses(changingTo: .day) == 1)
        #expect(store.losses(changingTo: .off) == 2)
        store.retention = .day
        #expect(texts(backups.copies(of: "History.json")[0]) == ["new"])
        store.retention = .off
        #expect(backups.copies(of: "History.json").isEmpty)
    }

    @Test func theDictionarySurvivesAnotherEncoding() throws {
        let url = try temporaryHistory().deletingLastPathComponent().appendingPathComponent("Dictionary.md")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let latin = try #require("- Chargebee\n- Matías\n".data(using: .isoLatin1))
        try latin.write(to: url)
        var dictionary = PersonalDictionary(contentsOf: [url])
        #expect(dictionary.entries.count == 2)
        dictionary.entries.append(.init(term: "Klinpig", misheard: "clin pig"))
        try dictionary.save(to: url)
        let backups = Backups(beside: url)
        #expect(try Data(contentsOf: backups.copies(of: "Dictionary.md")[0]) == latin)
        #expect(PersonalDictionary(contentsOf: [url]).entries.count == 3)

        try backups.save([url], as: .update)
        backups.forget(term: "Klinpig", in: "Dictionary.md")
        let left = PersonalDictionary(contentsOf: [backups.copies(of: "Dictionary.md", .update)[0]])
        #expect(left.entries.count == 2)
        #expect(!left.vocabulary.contains("Klinpig"))
    }
}
