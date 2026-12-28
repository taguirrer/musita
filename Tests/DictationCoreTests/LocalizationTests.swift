import Testing
@testable import DictationCore

@Suite struct LocalizationTests {
    @Test func startsInTheMacsLanguage() {
        #expect(UILanguage.suited(to: ["es-ES", "en-US"]) == .es)
        #expect(UILanguage.suited(to: ["ca-ES", "en-US"]) == .es)
        #expect(UILanguage.suited(to: ["en-GB", "es-ES"]) == .en)
    }

    @Test func anotherLanguageGoesByTheNextOneTheUserReads() {
        #expect(UILanguage.suited(to: ["fr-FR", "es-ES"]) == .es)
        #expect(UILanguage.suited(to: ["de-DE"]) == .en)
        #expect(UILanguage.suited(to: []) == .en)
    }
}
