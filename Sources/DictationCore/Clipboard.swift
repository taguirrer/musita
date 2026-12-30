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

    /// Whether it holds the same thing as `other` (a copy of the same text again, say).
    public func sameContent(as other: ClipItem) -> Bool {
        kind == other.kind && text == other.text && (kind != .image || imageFile == other.imageFile)
    }
}

/// A copied image, as a PNG: in its file, or only in memory when nothing is to be saved.
public struct ClipPNG: Equatable, Sendable {
    public enum Place: Sendable {
        case file(URL)
        case memory(Data)
    }

    /// No two images have the same.
    public let name: String
    public let place: Place

    public var data: Data? {
        switch place {
        case let .file(url): return try? Data(contentsOf: url)
        case let .memory(data): return data
        }
    }

    public static func == (one: ClipPNG, other: ClipPNG) -> Bool { one.name == other.name }
}

/// What was copied, newest first, in a JSON file on this Mac, with the images in a folder
/// beside it. Kept for as long as the dictation history is: with `.off`, only in memory, the
/// images too.
public final class ClipboardStore {
    public private(set) var items: [ClipItem] = []
    public var retention: HistoryStore.Retention {
        didSet {
            moveImages()
            prune()
            save()
            pruneBackups()
        }
    }

    private let url: URL?
    private let backups: Backups?
    private let folder: URL?
    /// The images that aren't in the folder, by name.
    private var unsaved: [String: Data] = [:]
    /// How much `unsaved` may take; past it the oldest images go.
    private let mostUnsaved: Int
    private static let limit = 500

    /// - Parameters:
    ///   - url: where to keep the list; nil keeps it in memory.
    ///   - folder: where the images go.
    public init(url: URL?, folder: URL?, retention: HistoryStore.Retention = .forever, mostUnsaved: Int = 200_000_000) {
        self.url = url
        self.folder = folder
        self.mostUnsaved = mostUnsaved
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
        deleteStrayImages()
    }

    /// How many copies changing to `retention` would delete: at once, or with `.off` on quit.
    public func losses(changingTo retention: HistoryStore.Retention, now: Date = Date()) -> Int {
        if retention == .off { return self.retention == .off ? 0 : items.count }
        guard let maxAge = retention.maxAge else { return 0 }
        return items.filter { now.timeIntervalSince($0.date) > maxAge }.count
    }

    /// An image's PNG.
    public func image(_ item: ClipItem) -> ClipPNG? {
        guard let folder, let name = item.imageFile else { return nil }
        return ClipPNG(name: name, place: unsaved[name].map(ClipPNG.Place.memory) ?? .file(folder.appendingPathComponent(name)))
    }

    /// Keeps an image's PNG, in the folder unless nothing is to be saved, and returns its name.
    public func storeImage(_ png: Data) -> String? {
        guard folder != nil else { return nil }
        let name = "\(UUID().uuidString).png"
        if retention == .off {
            unsaved[name] = png
            return name
        }
        return write(png, name) ? name : nil
    }

    private func write(_ png: Data, _ name: String) -> Bool {
        guard let folder else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try png.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            return false
        }
    }

    /// Takes the images to where `retention` says: out of the disk, or into it.
    private func moveImages() {
        guard let folder else { return }
        if retention == .off {
            var room = mostUnsaved - unsaved.values.reduce(0) { $0 + $1.count }
            for name in items.compactMap(\.imageFile) where unsaved[name] == nil {
                let file = folder.appendingPathComponent(name)
                // Those there is no room for go with the oldest, in `prune`.
                if room > 0, let png = try? Data(contentsOf: file) {
                    unsaved[name] = png
                    room -= png.count
                }
                try? FileManager.default.removeItem(at: file)
            }
        } else {
            for (name, png) in unsaved where write(png, name) { unsaved[name] = nil }
        }
    }

    /// Deletes the images in the folder that no item has: earlier versions left there those copied
    /// with `.off`. Where a list couldn't be read, some may belong to what was lost: they stay.
    private func deleteStrayImages() {
        guard let folder, let url else { return }
        if retention != .off {
            guard FileManager.default.fileExists(atPath: url.path),
                  backups?.copies(of: url.lastPathComponent, .damaged).isEmpty ?? true else { return }
        }
        let known = Set(items.compactMap(\.imageFile))
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "png" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
            && !known.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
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
        deleteStrayImages()
    }

    private func deleteImage(of item: ClipItem) {
        guard let folder, let name = item.imageFile else { return }
        unsaved[name] = nil
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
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
        if retention == .off, folder != nil {
            var room = mostUnsaved
            items.removeAll { item in
                guard let name = item.imageFile else { return false }
                if let png = unsaved[name], png.count <= room {
                    room -= png.count
                    return false
                }
                dropped.append(item)
                return true
            }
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
