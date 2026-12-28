import Foundation

/// When the Mac is free to train on the user's voice. Training takes some 6 GB of memory and the
/// whole GPU, so it only goes on while nobody is there.
public struct TrainingConditions: Equatable {
    /// Nil on a Mac without a battery.
    public var pluggedIn = true
    public var lidOpen = true
    /// Seconds since a key or the mouse was last touched.
    public var idle: TimeInterval = 0
    /// For how many seconds something has kept the screen on, a film or a call; nil if nothing does.
    public var screenKeptOn: TimeInterval?
    /// The app is dictating, in a meeting or in a chat.
    public var busy = false
    /// Bytes training could take, counting those the app gives back by letting go of its engine.
    public var memory: Int64 = 0
    /// macOS is slowing the Mac down, for its battery or its temperature.
    public var throttled = false

    public init() {}

    /// Why it isn't training.
    public enum Wait: Equatable {
        /// Minutes of voice there are and it takes.
        case voice(Int, of: Int)
        case power, lid, use, memory, throttled
    }

    /// The Mac has to have been left alone this long.
    public static let idleToStart: TimeInterval = 600
    /// Touched this recently, someone is back.
    static let idleToGoOn: TimeInterval = 5
    /// Programs keep the screen on for an instant with nobody there, as Chrome does to take a
    /// picture of a page: that is no film.
    static let screenToStop: TimeInterval = 15
    public static let memoryNeeded: Int64 = 6_000_000_000

    /// What is in the way of starting; nil when nothing is.
    public var toStart: Wait? {
        if !pluggedIn { return .power }
        if !lidOpen { return .lid }
        if busy || screenKeptOn != nil || idle < Self.idleToStart { return .use }
        if throttled { return .throttled }
        return memory < Self.memoryNeeded ? .memory : nil
    }

    /// What is in the way of going on, once started.
    public var toGoOn: Wait? {
        if !pluggedIn { return .power }
        if !lidOpen { return .lid }
        return busy || screenKeptOn ?? 0 >= Self.screenToStop || idle < Self.idleToGoOn ? .use : nil
    }

    /// Whether to keep the Mac from falling asleep, with something to train on: until it has been
    /// alone long enough, and for a while after if there is no memory yet. Not all night.
    public var worthStayingAwake: Bool {
        pluggedIn && lidOpen && idle < Self.idleToStart + 3600
    }
}

/// What the nights have come to, in a file with numbers and dates: nothing that was said.
public struct TrainingLog: Codable, Equatable {
    public struct Night: Codable, Equatable {
        public var date: Date
        public var dictations: Int
        public var minutes: Double
        /// On the dictations it wasn't trained on.
        public var before: Exam.Score
        public var after: Exam.Score
        public var accepted: Bool

        public init(date: Date, dictations: Int, minutes: Double, before: Exam.Score, after: Exam.Score, accepted: Bool) {
            self.date = date
            self.dictations = dictations
            self.minutes = minutes
            self.before = before
            self.after = after
            self.accepted = accepted
        }
    }

    /// A model that is trained and still has to be examined: someone came back before.
    public struct Pending: Codable, Equatable {
        /// The dictations it was trained on.
        public var studied: [UUID]
        public var minutes: Double
        /// The newest voice there was.
        public var upTo: Date

        public init(studied: [UUID], minutes: Double, upTo: Date) {
            self.studied = studied
            self.minutes = minutes
            self.upTo = upTo
        }
    }

    public var pending: Pending?
    /// The model file the user's own is made from; another one starts from scratch.
    public var original: String?
    /// Voice up to here has been trained on, or tried.
    public var upTo: Date?
    /// Not to be tried before: something went wrong, or there was less to train on than it seemed.
    public var notBefore: Date?
    public private(set) var nights: [Night] = []

    /// Minutes of new voice it takes to train.
    public static let minutesNeeded = 30.0

    public init() {}

    public init(contentsOf url: URL) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self = (try? Data(contentsOf: url)).flatMap { try? decoder.decode(TrainingLog.self, from: $0) } ?? TrainingLog()
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// The last ones are enough.
    public mutating func add(_ night: Night) {
        nights = Array((nights + [night]).suffix(30))
    }

    /// The night the model in use comes from.
    public var lastAccepted: Night? { nights.last { $0.accepted } }

    /// Back to the original: what was learned no longer counts, the voice since then does.
    public mutating func forget() {
        nights = []
        original = nil
    }

    /// Minutes of voice kept since the last training.
    public func newMinutes(_ files: [(url: URL, date: Date, bytes: Int)]) -> Double {
        let new = files.filter { file in upTo.map { file.date > $0 } ?? true }
        return VoiceStore.Usage(count: new.count, bytes: new.reduce(0) { $0 + $1.bytes }).minutes
    }
}
