import Foundation
import Testing
@testable import DictationCore

/// Moving what the app had as Susurro.
struct FormerNameTests {
    private let files = FileManager.default
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("musita-former-\(UUID().uuidString)")

    @Test func movesTheFolderAndLeavesALink() throws {
        defer { try? files.removeItem(at: folder) }
        let old = folder.appendingPathComponent("Susurro"), new = folder.appendingPathComponent("Musita")
        #expect(try !FormerName.moveFolder(from: old, to: new))
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        try "hola".write(to: old.appendingPathComponent("History.json"), atomically: true, encoding: .utf8)
        #expect(try FormerName.moveFolder(from: old, to: new))
        #expect(try String(contentsOf: new.appendingPathComponent("History.json"), encoding: .utf8) == "hola")
        #expect(try String(contentsOf: old.appendingPathComponent("History.json"), encoding: .utf8) == "hola")
        // Again: the link isn't a folder to move.
        #expect(try !FormerName.moveFolder(from: old, to: new))
        try files.removeItem(at: new)
        #expect(try !FormerName.moveFolder(from: old, to: new))
    }

    @Test func neverReplacesANewFolder() throws {
        defer { try? files.removeItem(at: folder) }
        let old = folder.appendingPathComponent("Susurro"), new = folder.appendingPathComponent("Musita")
        for place in [old, new] {
            try files.createDirectory(at: place, withIntermediateDirectories: true)
            try place.lastPathComponent.write(to: place.appendingPathComponent("a"), atomically: true, encoding: .utf8)
        }
        #expect(try !FormerName.moveFolder(from: old, to: new))
        #expect(try String(contentsOf: new.appendingPathComponent("a"), encoding: .utf8) == "Musita")
        #expect(try String(contentsOf: old.appendingPathComponent("a"), encoding: .utf8) == "Susurro")
    }

    @Test func copiesOnlyTheSettingsThatAreMissing() throws {
        let domain = "musita-former-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("es", forKey: "language")
        FormerName.copySettings(["language": "en", "sounds": false, "extraDictionaries": ["/a"]], to: defaults, domain: domain)
        #expect(defaults.string(forKey: "language") == "es")
        #expect(defaults.object(forKey: "sounds") as? Bool == false)
        #expect(defaults.stringArray(forKey: "extraDictionaries") == ["/a"])
    }
}
