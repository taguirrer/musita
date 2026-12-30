import Foundation
import Testing
@testable import DictationCore

@Suite final class ClipboardStoreTests {
    private let place = FileManager.default.temporaryDirectory.appendingPathComponent("clipboard-\(UUID().uuidString)")
    private var list: URL { place.appendingPathComponent("Clipboard.json") }
    private var folder: URL { place.appendingPathComponent("Clipboard") }
    private var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    deinit { try? FileManager.default.removeItem(at: place) }

    private func open(_ retention: HistoryStore.Retention, mostUnsaved: Int = 1000) -> ClipboardStore {
        ClipboardStore(url: list, folder: folder, retention: retention, mostUnsaved: mostUnsaved)
    }

    @discardableResult
    private func copy(_ png: String, to store: ClipboardStore) throws -> ClipItem {
        let item = ClipItem(kind: .image, text: "", imageFile: try #require(store.storeImage(Data(png.utf8))))
        store.add(item)
        return item
    }

    private func pngs(_ store: ClipboardStore) -> [String] {
        store.items.map { store.image($0)?.data.map { String(decoding: $0, as: UTF8.self) } ?? "gone" }
    }

    @Test func savesImagesNextToTheList() throws {
        try copy("one", to: open(.forever))
        #expect(files.count == 1)
        #expect(pngs(open(.forever)) == ["one"])
    }

    @Test func offNeverWritesAnImage() throws {
        let store = open(.off)
        let item = try copy("one", to: store)
        try copy("two", to: store)
        #expect(files.isEmpty)
        #expect(pngs(store) == ["two", "one"])
        store.remove(id: item.id)
        #expect(pngs(store) == ["two"])
        #expect(open(.off).items.isEmpty)
    }

    @Test func turningItOffTakesTheImagesOffTheDisk() throws {
        let store = open(.forever)
        try copy("one", to: store)
        store.retention = .off
        #expect(files.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: list.path))
        #expect(pngs(store) == ["one"])
        store.retention = .month
        #expect(files.count == 1)
        #expect(pngs(open(.month)) == ["one"])
    }

    @Test func offDropsTheOldestImagesPastItsRoom() throws {
        let store = open(.forever, mostUnsaved: 6)
        for png in ["one", "two", "six"] { try copy(png, to: store) }
        store.add(ClipItem(kind: .text, text: "words"))
        store.retention = .off
        #expect(store.items.map(\.kind) == [.text, .image, .image])
        #expect(files.isEmpty)
        try copy("ten", to: store)
        #expect(pngs(store) == ["ten", "gone", "six"])  // the text has no image
    }

    @Test func deletesImagesLeftByEarlierVersions() throws {
        try copy("one", to: open(.forever))
        let kept = files
        let stray = folder.appendingPathComponent("\(UUID().uuidString).png"), other = folder.appendingPathComponent("mine.png")
        for file in [stray, other] { try Data("x".utf8).write(to: file) }
        _ = open(.forever)
        #expect(files == (kept + ["mine.png"]).sorted())
        _ = open(.off)
        #expect(files == ["mine.png"])
        #expect(!FileManager.default.fileExists(atPath: list.path))
    }

    @Test func aListThatCannotBeReadLosesNoImages() throws {
        try copy("one", to: open(.forever))
        try Data("[{".utf8).write(to: list)
        let store = open(.forever)
        #expect(store.items.isEmpty)
        try copy("two", to: store)
        _ = open(.forever)
        #expect(files.count == 2)
        store.clear()
        #expect(files.isEmpty)
    }
}
