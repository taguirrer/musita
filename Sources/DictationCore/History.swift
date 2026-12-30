import Foundation

/// One finished dictation.
public struct Dictation: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var date: Date
    public var text: String
    /// Length of the recording.
    public var audioSeconds: Double
    public var engine: String
    /// Name of the app it was dictated into, when known.
    public var app: String?
    /// A meeting's transcript rather than a dictation. Nil in histories from before meetings.
    public var isMeeting: Bool?

    public init(date: Date = Date(), text: String, audioSeconds: Double, engine: String, app: String? = nil) {
        self.date = date
        self.text = text
        self.audioSeconds = audioSeconds
        self.engine = engine
        self.app = app
    }

    public var words: Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// The dictations made so far, newest first, in a JSON file on this Mac (or in memory only).
public final class HistoryStore {
    public enum Retention: String, CaseIterable {
        case forever, month, day, off

        public var title: String {
            switch self {
            case .forever: return "Keep forever"
            case .month: return "Keep 30 days"
            case .day: return "Keep 24 hours"
            case .off: return "Don't save (forget on quit)"
            }
        }

        var maxAge: TimeInterval? {
            switch self {
            case .forever, .off: return nil
            case .month: return 30 * 86_400
            case .day: return 86_400
            }
        }
    }

    public struct Stats: Equatable {
        public var dictations = 0
        public var words = 0
        public var wordsToday = 0
        public var audioSeconds = 0.0
        /// Days in a row with at least one dictation.
        public var streak = 0

        public init() {}

        public init(of items: [Dictation], now: Date = Date(), calendar: Calendar = .current) {
            for item in items {
                dictations += 1
                words += item.words
                audioSeconds += item.audioSeconds
                if calendar.isDate(item.date, inSameDayAs: now) { wordsToday += item.words }
            }
            // Days in a row with a dictation, ending today, or yesterday if today has none yet.
            let days = Set(items.map { calendar.startOfDay(for: $0.date) })
            var day = calendar.startOfDay(for: now)
            if !days.contains(day), let yesterday = calendar.date(byAdding: .day, value: -1, to: day) { day = yesterday }
            while days.contains(day), let before = calendar.date(byAdding: .day, value: -1, to: day) {
                streak += 1
                day = before
            }
        }

        /// Speaking speed over everything dictated; 0 until there is something to measure.
        public var wordsPerMinute: Int {
            audioSeconds > 0 ? Int((Double(words) / (audioSeconds / 60)).rounded()) : 0
        }
    }

    public private(set) var items: [Dictation] = []
    /// `.off` keeps dictations in memory and deletes the file.
    public var retention: Retention {
        didSet {
            prune()
            save()
            pruneBackups()
        }
    }

    private let url: URL?
    private let backups: Backups?
    private var backupsPruned = Date.distantPast
    private static let limit = 1000

    /// - Parameter url: where to keep the history; nil keeps it in memory whatever `retention` says.
    public init(url: URL?, retention: Retention = .forever) {
        self.url = url
        self.retention = retention
        backups = url.map(Backups.init(beside:))
        if retention != .off, let url {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            items = SavedList.load(url, decoder)
        }
        prune()
        if retention == .off { save() }
        pruneBackups()
    }

    /// How many dictations changing to `retention` would delete: at once, or with `.off` on quit.
    public func losses(changingTo retention: Retention, now: Date = Date()) -> Int {
        if retention == .off { return self.retention == .off ? 0 : items.count }
        guard let maxAge = retention.maxAge else { return 0 }
        return items.filter { now.timeIntervalSince($0.date) > maxAge }.count
    }

    public func add(_ dictation: Dictation) {
        items.insert(dictation, at: 0)
        prune()
        save()
        if Date().timeIntervalSince(backupsPruned) > 3600 { pruneBackups() }
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
        if let url { backups?.forget(id: id, in: url.lastPathComponent) }
    }

    public func clear() {
        items = []
        save()
        if let url { backups?.forgetAll(url.lastPathComponent) }
    }

    public func stats(now: Date = Date(), calendar: Calendar = .current) -> Stats {
        Stats(of: items, now: now, calendar: calendar)
    }

    private func prune(now: Date = Date()) {
        if let maxAge = retention.maxAge { items.removeAll { now.timeIntervalSince($0.date) > maxAge } }
        // Meetings don't count: a month of dictations would push them out.
        var room = Self.limit
        items.removeAll {
            if $0.isMeeting == true { return false }
            room -= 1
            return room < 0
        }
    }

    /// The copies keep nothing for longer than the history does.
    private func pruneBackups(now: Date = Date()) {
        guard let url, let backups else { return }
        backupsPruned = now
        if retention == .off {
            backups.forgetAll(url.lastPathComponent)
        } else if let maxAge = retention.maxAge {
            backups.forget(before: now.addingTimeInterval(-maxAge), in: url.lastPathComponent)
        }
    }

    private func save() {
        guard let url else { return }
        if retention == .off {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        // Dictations are private: readable by this user only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
