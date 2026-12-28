import CryptoKit
import Foundation
import Testing
@testable import DictationCore

/// A server that answers each request with the next of `answers`, and notes what was asked for.
private final class FakeServer: URLProtocol {
    enum Answer {
        /// The file from where it was asked, cut off after this many bytes if given.
        case file(Data, cutAfter: Int? = nil)
        /// The whole file with a 200, whatever was asked for.
        case whole(Data)
        case status(Int)
        /// The first bytes, and then silence.
        case stall(Data, after: Int)
    }

    private static let lock = NSLock()
    private static var answers: [String: [Answer]] = [:]
    private static var ranges: [String: [String?]] = [:]

    static func expect(_ url: URL, _ list: [Answer]) { lock.withLock { answers[url.path] = list; ranges[url.path] = [] } }
    static func asked(_ url: URL) -> [String?] { lock.withLock { ranges[url.path] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!, range = request.value(forHTTPHeaderField: "Range")
        let answer: Answer = Self.lock.withLock {
            Self.ranges[url.path, default: []].append(range)
            let left = Self.answers[url.path] ?? []
            Self.answers[url.path] = Array(left.dropFirst())
            return left.first ?? .status(404)
        }
        let from = range.flatMap { Int($0.dropFirst("bytes=".count).dropLast()) } ?? 0
        func head(_ status: Int, _ headers: [String: String] = [:]) {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        }
        func send(_ data: Data, partial: Bool) {
            head(partial ? 206 : 200, partial ? ["Content-Range": "bytes \(from)-\(from + data.count - 1)/*"] : [:])
        }
        switch answer {
        case let .status(status):
            head(status)
            client?.urlProtocolDidFinishLoading(self)
        case let .whole(data):
            head(200)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case let .stall(data, after):
            send(data, partial: from > 0)
            client?.urlProtocol(self, didLoad: data.dropFirst(from).prefix(after))
        case let .file(data, cut):
            let rest = data.dropFirst(from)
            send(rest, partial: from > 0)
            client?.urlProtocol(self, didLoad: cut.map { rest.prefix($0) } ?? rest)
            guard cut != nil else { client?.urlProtocolDidFinishLoading(self); return }
            // Not at once: URLSession throws away the data it hasn't handed over when it fails.
            Thread.sleep(forTimeInterval: 0.1)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        }
    }
}

@Suite struct FileDownloadTests {
    private let file = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("musita-download-\(UUID().uuidString)")
    private var destination: URL { folder.appendingPathComponent("model.bin") }
    private var part: URL { FileDownload.part(of: destination) }
    private let url = URL(string: "https://models.test/\(UUID().uuidString)")!

    private static func sum(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func make(pauses: [Double] = [0.01, 0.01], progress: @escaping (Int64, FileDownload.Phase) -> Void = { _, _ in },
                      done: @escaping (Result<Void, FileDownload.Failure>) -> Void) -> FileDownload {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        return FileDownload(url: url, to: destination, bytes: Int64(file.count), sha256: Self.sum(file),
                            configuration: configuration, pauses: pauses, onProgress: progress, onDone: done)
    }

    /// Downloads with these answers and returns what went wrong, or nil.
    private func run(_ answers: [FakeServer.Answer], pauses: [Double] = [0.01, 0.01]) async -> FileDownload.Failure? {
        FakeServer.expect(url, answers)
        let result = await withCheckedContinuation { done in make(pauses: pauses) { done.resume(returning: $0) }.start() }
        if case let .failure(failure) = result { return failure }
        return nil
    }

    private func keep(_ data: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: part)
    }

    private var isWhole: Bool { (try? Data(contentsOf: destination)) == file && !FileManager.default.fileExists(atPath: part.path) }

    @Test func bringsTheFile() async {
        #expect(await run([.file(file)]) == nil)
        #expect(isWhole)
        #expect(FakeServer.asked(url) == [nil])
    }

    @Test func goesOnWhereTheConnectionBroke() async {
        #expect(await run([.file(file, cutAfter: 70_000), .file(file, cutAfter: 50_000), .file(file)]) == nil)
        #expect(isWhole)
        #expect(FakeServer.asked(url) == [nil, "bytes=70000-", "bytes=120000-"])
    }

    @Test func goesOnWhereTheLastLaunchLeftIt() async throws {
        try keep(file.prefix(150_000))
        #expect(FileDownload.bytesKept(of: destination) == 150_000)
        #expect(await run([.file(file)]) == nil)
        #expect(isWhole)
        #expect(FakeServer.asked(url) == ["bytes=150000-"])
    }

    @Test func aWholeOneOnlyNeedsChecking() async throws {
        try keep(file)
        #expect(await run([]) == nil)
        #expect(isWhole)
        #expect(FakeServer.asked(url).isEmpty)
    }

    @Test func startsOverWhenTheServerSendsItAll() async throws {
        try keep(Data(repeating: 7, count: 90_000))
        #expect(await run([.whole(file)]) == nil)
        #expect(isWhole)
    }

    @Test func aDamagedFileIsNeverLeftInPlace() async throws {
        try keep(Data(repeating: 7, count: 90_000))
        #expect(await run([.file(file)]) == .damaged)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(FileDownload.bytesKept(of: destination) == 0)
    }

    @Test func moreThanExpectedIsDamaged() async {
        #expect(await run([.whole(file + file)]) == .damaged)
        #expect(FileDownload.bytesKept(of: destination) == 0)
    }

    @Test func triesAgainWhenTheServerIsBusy() async {
        #expect(await run([.status(503), .status(429), .file(file)]) == nil)
        #expect(isWhole)
    }

    @Test func givesUpAndKeepsWhatArrived() async {
        #expect(await run([.file(file, cutAfter: 70_000), .status(503), .status(503), .status(503)]) == .http(503))
        #expect(FileDownload.bytesKept(of: destination) == 70_000)
    }

    @Test func aMissingFileIsntRetried() async {
        #expect(await run([.status(404), .file(file)]) == .http(404))
        #expect(FakeServer.asked(url).count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingDeletesWhatArrived() async {
        FakeServer.expect(url, [.stall(file, after: 60_000)])
        let destination = destination
        let result = await withCheckedContinuation { done in
            let download = make { done.resume(returning: $0) }
            download.start()
            Task {
                for _ in 0..<200 where FileDownload.bytesKept(of: destination) == 0 { try? await Task.sleep(for: .milliseconds(10)) }
                download.cancel()
            }
        }
        #expect(throws: FileDownload.Failure.cancelled) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }

    @Test func picksTheEngineForTheMac() {
        func mac(_ memory: Int) -> MachineProfile { MachineProfile(chip: "Apple M2", memoryGB: memory, performanceCores: 4) }
        #expect(mac(16).suitsCohere(language: "es-ES"))
        #expect(mac(16).suitsCohere(language: "zh-Hans-CN"))
        #expect(mac(16).suitsCohere(language: nil))
        #expect(!mac(16).suitsCohere(language: "ca-ES"))
        #expect(!mac(8).suitsCohere(language: "es-ES"))
    }
}
