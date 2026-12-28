import Testing
@testable import DictationCore

@Suite struct NewsTests {
    private func release(_ id: String, steps: Int = 2) -> NewsRelease {
        NewsRelease(id: id, title: id, steps: (0..<steps).map { NewsStep(symbol: "star", title: "\(id) \($0)", body: "") })
    }

    /// Newest first, as the catalogue lists them.
    private var catalogue: [NewsRelease] { [release("c"), release("b"), release("a")] }

    @Test func showsWhatIsUnseenOldestFirst() {
        let unseen = News.unseen(catalogue, seen: ["a"], newUser: false)
        #expect(unseen.map(\.id) == ["b", "c"])
    }

    @Test func nothingOnceAllAreSeen() {
        #expect(News.unseen(catalogue, seen: ["a", "b", "c"], newUser: false).isEmpty)
    }

    @Test func aNewUserGetsNone() {
        #expect(News.unseen(catalogue, seen: [], newUser: true).isEmpty)
    }

    @Test func someoneWhoUsedItBeforeNewsExistedGetsEverything() {
        #expect(News.unseen(catalogue, seen: [], newUser: false).map(\.id) == ["a", "b", "c"])
    }

    @Test func pagesFollowReleasesInOrder() {
        let pages = News.pages([release("a", steps: 1), release("b", steps: 2)])
        #expect(pages.map(\.step.title) == ["a 0", "b 0", "b 1"])
        #expect(pages.map(\.release.id) == ["a", "b", "b"])
    }
}
