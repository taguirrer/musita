import Foundation

/// What an AI assistant can ask the open app to do, or to tell, through `musita-mcp`.
public enum AssistantRequest: Codable, Equatable {
    /// - Parameter value: as the assistant wrote it: see `AppSetting.parse`.
    case change(setting: String, value: String)
    /// What is nil stays as it is.
    case styleApp(app: String, style: String?, drawnOut: Bool?)
    case unstyleApp(app: String)
    case addWord(term: String, misheard: String, note: String)
    case removeWord(term: String)
    case addSnippet(trigger: String, expansion: String)
    case removeSnippet(trigger: String)
    case ignoreLearned(heard: String, meant: String)
    case delete(ids: [UUID])
    case perform(Action)
    /// What the app is doing now. The only one that changes nothing.
    case state

    public enum Action: String, Codable, CaseIterable {
        case startMeeting = "start_meeting"
        case stopMeeting = "stop_meeting"
        case startChat = "start_chat"
        case stopChat = "stop_chat"
        case useOriginalModel = "use_original_model"
        case openWindow = "open_window"
    }
}

/// How it went, worded for the assistant.
public struct AssistantReply: Codable, Equatable {
    public var isDone: Bool
    public var text: String

    public static func done(_ text: String) -> Self { Self(isDone: true, text: text) }
    public static func refused(_ text: String) -> Self { Self(isDone: false, text: text) }
}

/// A socket file only this user can open, over which `musita-mcp` asks and the app answers: one
/// request and one reply a connection, each a line of JSON. The server doesn't change the app's
/// files or preferences itself: the app keeps them in memory and would write over them, and only
/// the app can ask the user.
///
/// Any program the user runs can write to it, as it can start the server. So nothing the user
/// would want to be asked about may go through without asking.
public enum AssistantChannel {
    /// How long the user has to answer a question.
    public static let userPatience = 45.0
    /// Under the minute after which assistants give up on a tool.
    static let replyPatience = 55
    private static let longestLine = 1 << 18

    public enum Failure: Error { case notOpen, noReply }

    /// Asks the app that listens at `url` and waits for its reply.
    public static func ask(_ request: AssistantRequest, at url: URL) throws -> AssistantReply {
        let socket = try open()
        defer { close(socket) }
        limit(socket, seconds: replyPatience)
        guard withAddress(url, { connect(socket, $0, $1) }) == 0 else { throw Failure.notOpen }
        guard send(try JSONEncoder().encode(request), to: socket), let line = receive(from: socket),
              let reply = try? JSONDecoder().decode(AssistantReply.self, from: line) else { throw Failure.noReply }
        return reply
    }

    fileprivate static func open() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.notOpen }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        silence(descriptor)
        return descriptor
    }

    /// Writing to a program that has gone fails instead of ending this one.
    fileprivate static func silence(_ descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    fileprivate static func limit(_ descriptor: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(descriptor, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    /// Nil when the path is longer than a socket's can be.
    fileprivate static func withAddress(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32? {
        var address = sockaddr_un()
        let path = Array(url.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    fileprivate static func send(_ line: Data, to descriptor: Int32) -> Bool {
        var rest = line + [0x0A]
        while !rest.isEmpty {
            let sent = rest.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            guard sent > 0 else { return false }
            rest = Data(rest.dropFirst(sent))
        }
        return true
    }

    fileprivate static func receive(from descriptor: Int32) -> Data? {
        var line = Data(), piece = [UInt8](repeating: 0, count: 4096)
        while line.count < longestLine {
            let count = read(descriptor, &piece, piece.count)
            guard count > 0 else { return nil }
            if let end = piece[..<count].firstIndex(of: 0x0A) { return line + piece[..<end] }
            line += piece[..<count]
        }
        return nil
    }
}

/// The app's end of the channel, open for as long as it is kept.
public final class AssistantListener {
    public typealias Answer = (AssistantRequest, @escaping (AssistantReply) -> Void) -> Void

    private let source: DispatchSourceRead
    private let url: URL

    /// Nil if it can't listen there.
    /// - Parameter answer: called on the main queue; replies, once, when it knows.
    public init?(at url: URL, answer: @escaping Answer) {
        guard let descriptor = try? AssistantChannel.open() else { return nil }
        // Left by an app that didn't get to close it. Only one copy of the app runs at a time.
        unlink(url.path)
        guard AssistantChannel.withAddress(url, { bind(descriptor, $0, $1) }) == 0,
              chmod(url.path, 0o600) == 0, listen(descriptor, 8) == 0 else {
            close(descriptor)
            return nil
        }
        self.url = url
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        let queue = DispatchQueue(label: "musita.assistants", attributes: .concurrent)
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler {
            let peer = accept(descriptor, nil, nil)
            guard peer >= 0 else { return }
            queue.async { Self.serve(peer, answer) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit {
        source.cancel()
        unlink(url.path)
    }

    private static func serve(_ peer: Int32, _ answer: @escaping Answer) {
        _ = fcntl(peer, F_SETFD, FD_CLOEXEC)
        _ = fcntl(peer, F_SETFL, 0)
        AssistantChannel.silence(peer)
        AssistantChannel.limit(peer, seconds: 5)
        var user = uid_t(), group = gid_t()
        guard getpeereid(peer, &user, &group) == 0, user == geteuid(), let line = AssistantChannel.receive(from: peer) else {
            close(peer)
            return
        }
        func reply(_ reply: AssistantReply) {
            if let data = try? JSONEncoder().encode(reply) { _ = AssistantChannel.send(data, to: peer) }
            close(peer)
        }
        guard let request = try? JSONDecoder().decode(AssistantRequest.self, from: line) else {
            // Musita was updated and the assistant still runs the server of before.
            return reply(.refused("Musita doesn't understand this request. Ask the user to quit and reopen the assistant's app, and try again."))
        }
        DispatchQueue.main.async {
            answer(request) { result in DispatchQueue.global(qos: .userInitiated).async { reply(result) } }
        }
    }
}
