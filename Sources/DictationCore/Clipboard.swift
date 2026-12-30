import Foundation

/// One thing that was on the clipboard: text, an image (kept as a PNG file of its own) or files.
public struct ClipItem: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable { case text, image, files }

    public var id = UUID()
    public var date: Date
    public var kind: Kind
    /// The text; for files, their paths, one per line.
    public var text: String
    /// For an image: the PNG's file name in the clipboard folder.
    public var imageFile: String?
    /// For an image: its size in pixels, for the row.
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// The app in front when it was copied.
    public var app: String?

    public init(date: Date = Date(), kind: Kind, text: String, imageFile: String? = nil,
                pixelWidth: Int? = nil, pixelHeight: Int? = nil, app: String? = nil) {
        self.date = date
        self.kind = kind
        self.text = text
        self.imageFile = imageFile
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.app = app
    }

    /// The files' paths.
    public var paths: [String] { kind == .files ? text.split(separator: "\n").map(String.init) : [] }

    /// One line for a list or the pill.
    public var summary: String {
        switch kind {
        case .text:
            return text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        case .image:
            if let pixelWidth, let pixelHeight { return tr("Imagen · \(pixelWidth)×\(pixelHeight)", "Image · \(pixelWidth)×\(pixelHeight)") }
            return tr("Imagen", "Image")
        case .files:
            let names = paths.map { ($0 as NSString).lastPathComponent }
            return names.count == 1 ? names[0] : tr("\(names.count) archivos: ", "\(names.count) files: ") + names.joined(separator: ", ")
        }
    }

    /// Whether its text, or the files' paths, have every word of `query`, in any order, case or
    /// accents, and it was copied in an app with `app` in its name.
    public func matches(_ query: String, app wanted: String = "") -> Bool {
        if !wanted.isEmpty, app?.range(of: wanted, options: HistoryLibrary.loosely) == nil { return false }
        return HistoryLibrary.words(query).allSatisfy { text.range(of: $0, options: HistoryLibrary.loosely) != nil }
    }

    /// Whether it holds the same thing as `other` (a copy of the same text again, say).
    public func sameContent(as other: ClipItem) -> Bool {
        kind == other.kind && text == other.text && (kind != .image || imageFile == other.imageFile)
    }
}

/// What was copied, newest first, in a JSON file on this Mac, with the images in a folder
/// beside it. Kept for as long as the dictation history is.
public final class ClipboardStore {
    public private(set) var items: [ClipItem] = []
    public var retention: HistoryStore.Retention {
        didSet {
            prune()
            save()
            pruneBackups()
        }
    }

    private let url: URL?
    private let backups: Backups?
    private let folder: URL?
    private static let limit = 500

    /// - Parameters:
    ///   - url: where to keep the list; nil keeps it in memory.
    ///   - folder: where the images go.
    public init(url: URL?, folder: URL?, retention: HistoryStore.Retention = .forever) {
        self.url = url
        self.folder = folder
        self.retention = retention
        backups = url.map(Backups.init(beside:))
        if retention != .off, let url {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            items = SavedList.load(url, decoder)
        }
        prune()
        pruneBackups()
    }

    /// How many copies changing to `retention` would delete: at once, or with `.off` on quit.
    public func losses(changingTo retention: HistoryStore.Retention, now: Date = Date()) -> Int {
        if retention == .off { return self.retention == .off ? 0 : items.count }
        guard let maxAge = retention.maxAge else { return 0 }
        return items.filter { now.timeIntervalSince($0.date) > maxAge }.count
    }

    /// The same list, for another program than the app that keeps it: nothing is touched. Newest
    /// first, without what is past `retention`, which the app only deletes while it is open.
    public static func peek(_ url: URL, retention: HistoryStore.Retention, now: Date = Date()) throws -> [ClipItem] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items: [ClipItem] = try SavedList.peek(url, decoder)
        return items.filter { item in retention.maxAge.map { now.timeIntervalSince(item.date) <= $0 } ?? true }.sorted { $0.date > $1.date }
    }

    /// Where an image's PNG is.
    public func imageURL(_ item: ClipItem) -> URL? {
        guard let folder, let name = item.imageFile else { return nil }
        return folder.appendingPathComponent(name)
    }

    /// Saves an image's PNG in the folder and returns its file name.
    public func storeImage(_ png: Data) -> String? {
        guard let folder else { return nil }
        let name = "\(UUID().uuidString).png"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try png.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return name
        } catch {
            return nil
        }
    }

    /// Adds `item` at the top. The same content copied again moves up instead of repeating.
    public func add(_ item: ClipItem) {
        if let index = items.firstIndex(where: { $0.sameContent(as: item) }) {
            var again = items.remove(at: index)
            again.date = item.date
            items.insert(again, at: 0)
        } else {
            items.insert(item, at: 0)
        }
        prune()
        save()
    }

    public func remove(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        deleteImage(of: items.remove(at: index))
        save()
        if let url { backups?.forget(id: id, in: url.lastPathComponent) }
    }

    public func clear() {
        items.forEach(deleteImage)
        items = []
        save()
        if let url { backups?.forgetAll(url.lastPathComponent) }
    }

    private func deleteImage(of item: ClipItem) {
        if let file = imageURL(item) { try? FileManager.default.removeItem(at: file) }
    }

    private func prune(now: Date = Date()) {
        var dropped: [ClipItem] = []
        if let maxAge = retention.maxAge {
            dropped += items.filter { now.timeIntervalSince($0.date) > maxAge }
            items.removeAll { now.timeIntervalSince($0.date) > maxAge }
        }
        if items.count > Self.limit {
            dropped += items[Self.limit...]
            items.removeLast(items.count - Self.limit)
        }
        dropped.forEach(deleteImage)
    }

    /// Only a damaged list is ever copied; the copy lasts no longer than the list would.
    private func pruneBackups(now: Date = Date()) {
        guard let url, let backups else { return }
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
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
