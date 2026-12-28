import AppKit
import Testing
@testable import DictationCore

/// On clipboards of their own: the user's isn't touched.
@MainActor
@Suite struct LentClipboardTests {
    static let own = NSPasteboard.PasteboardType("test.own")
    let pasteboard = NSPasteboard.withUniqueName()

    func lent() -> LentClipboard {
        pasteboard.clearContents()
        pasteboard.setString("copied before", forType: .string)
        return LentClipboard(pasteboard, ownType: Self.own, grace: 0.1)
    }

    var text: String? { pasteboard.string(forType: .string) }
    func wait(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    @Test func aSlowAppStillGetsTheText() async throws {
        let lent = lent()
        lent.lend("dictated", markers: [Self.own])
        try await wait(0.5)
        #expect(text == "dictated")
        try await wait(0.4)
        #expect(text == "copied before")
        #expect(pasteboard.types?.contains(Self.own) == true)
    }

    @Test func aNewCopyIsLeftAlone() async throws {
        let lent = lent()
        lent.lend("dictated", markers: [])
        #expect(text == "dictated")
        pasteboard.clearContents()
        pasteboard.setString("copied after", forType: .string)
        try await wait(0.4)
        #expect(text == "copied after")
    }

    @Test func twoInARowGiveBackWhatTheUserCopied() async throws {
        let lent = lent()
        lent.lend("one", markers: [])
        #expect(text == "one")
        lent.lend("two", markers: [])
        try await wait(0.4)
        #expect(text == "two")
        try await wait(0.4)
        #expect(text == "copied before")
    }
}
