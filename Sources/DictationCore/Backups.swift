import Foundation

/// Copies of what the user would miss most, in a `Backups` folder next to the files: one
/// before each new version first runs, and one of any file that couldn't be read, before it is
/// written over. The last few of each are kept. What the user deletes, and what outlives the
/// retention they chose, is taken out of the copies too.
public struct Backups {
    public enum Kind: String { case update, damaged }

    /// How many copies of a file are kept, of each kind.
    public static let limit = 3

    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// The backups of the files in the same folder as `url`.
    public init(beside url: URL) {
        self.init(folder: url.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true))
    }

    private var fm: FileManager { .default }

    /// Copies `files`, those that exist, together.
    public func save(_ files: [URL], as kind: Kind, now: Date = Date()) throws {
        let files = files.filter { fm.fileExists(atPath: $0.path) }
        guard !files.isEmpty else { return }
        // Sorts by date as text; the end tells apart two in the same second.
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let place = folder.appendingPathComponent("\(stamp) \(kind.rawValue) \(UUID().uuidString.prefix(4))", isDirectory: true)
        try fm.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for file in files {
            let copy = place.appendingPathComponent(file.lastPathComponent)
            try fm.copyItem(at: file, to: copy)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        }
        for file in files {
            for old in copies(of: file.lastPathComponent, kind).dropFirst(Self.limit) { delete(old) }
        }
    }

    /// Sets aside a file that can't be read, so that saving over it loses nothing. Once is
    /// enough for the same contents.
    func keepDamaged(_ file: URL) {
        if let last = copies(of: file.lastPathComponent, .damaged).first,
           fm.contentsEqual(atPath: last.path, andPath: file.path) { return }
        do {
            try save([file], as: .damaged)
        } catch {
            // It can't be copied: moved, at least nothing is written over it.
            let stamp = Int(Date().timeIntervalSince1970)
            try? fm.moveItem(at: file, to: file.appendingPathExtension("damaged-\(stamp)"))
        }
    }

    /// The copies of the file called `name`, newest first.
    public func copies(of name: String, _ kind: Kind? = nil) -> [URL] {
        let places = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return places
            .filter { place in kind.map { place.lastPathComponent.contains(" \($0.rawValue) ") } ?? true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { $0.appendingPathComponent(name) }
            .filter { fm.fileExists(atPath: $0.path) }
    }

    private func delete(_ copy: URL) {
        try? fm.removeItem(at: copy)
        let place = copy.deletingLastPathComponent()
        if (try? fm.contentsOfDirectory(atPath: place.path))?.isEmpty == true { try? fm.removeItem(at: place) }
    }

    // MARK: Forgetting

    /// Deletes every copy of a file.
    public func forgetAll(_ name: String) { copies(of: name).forEach(delete) }

    /// Takes one item out of the copies of a JSON list.
    public func forget(id: UUID, in name: String) {
        for copy in copies(of: name) {
            // A copy too damaged to take the item out of goes whole, if it is in there.
            edit(copy, dropping: { ($0["id"] as? String) == id.uuidString },
                 unreadable: { $0.range(of: Data(id.uuidString.utf8)) != nil })
        }
    }

    /// Takes the items from before `date` out of the copies of a JSON list.
    public func forget(before date: Date, in name: String) {
        let dates = ISO8601DateFormatter()
        for copy in copies(of: name) {
            let copied = copy.deletingLastPathComponent().lastPathComponent.prefix { $0 != " " }
            let stamp = dates.string(from: date).replacingOccurrences(of: ":", with: "-")
            edit(copy, dropping: { item in (item["date"] as? String).flatMap(dates.date(from:)).map { $0 < date } ?? false },
                 unreadable: { _ in String(copied) < stamp })
        }
    }

    /// Takes a term out of the copies of the dictionary.
    public func forget(term: String, in name: String) {
        for copy in copies(of: name) {
            guard let data = try? Data(contentsOf: copy) else { continue }
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            let kept = lines.filter { PersonalDictionary(markdown: $0).entries.first?.term != term }
            if kept.count < lines.count { write(Data(kept.joined(separator: "\n").utf8), to: copy) }
        }
    }

    private func edit(_ copy: URL, dropping: ([String: Any]) -> Bool, unreadable: (Data) -> Bool) {
        guard let data = try? Data(contentsOf: copy) else { return }
        guard let items = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            if unreadable(data) { delete(copy) }
            return
        }
        let kept = items.filter { !(($0 as? [String: Any]).map(dropping) ?? false) }
        guard kept.count < items.count, let out = try? JSONSerialization.data(withJSONObject: kept) else { return }
        write(out, to: copy)
    }

    private func write(_ data: Data, to copy: URL) {
        do {
            try data.write(to: copy, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        } catch {
            delete(copy)  // better no copy than one with what was deleted
        }
    }
}

/// Reads the lists the app keeps as JSON without ever taking a damaged file for an empty one:
/// the next save would write over it.
enum SavedList {
    private struct Readable<Item: Decodable>: Decodable {
        let item: Item?
        init(from decoder: Decoder) { item = try? Item(from: decoder) }
    }

    /// What the file holds. If it can't all be read, a copy is set aside first, and what comes
    /// back is the items that can be or, when there are none, those of the last backup.
    static func load<Item: Decodable>(_ url: URL, _ decoder: JSONDecoder) -> [Item] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try? Data(contentsOf: url)
        if let items = data.flatMap({ try? decoder.decode([Item].self, from: $0) }) { return items }
        let backups = Backups(beside: url)
        backups.keepDamaged(url)
        let readable = data.flatMap { try? decoder.decode([Readable<Item>].self, from: $0) }?.compactMap(\.item) ?? []
        guard readable.isEmpty else { return readable }
        for copy in backups.copies(of: url.lastPathComponent, .update) {
            if let items = (try? Data(contentsOf: copy)).flatMap({ try? decoder.decode([Item].self, from: $0) }) { return items }
        }
        return []
    }

    /// What can be read of the file, touching nothing: for another program than the app that
    /// keeps it.
    static func peek<Item: Decodable>(_ url: URL, _ decoder: JSONDecoder) throws -> [Item] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try decoder.decode([Readable<Item>].self, from: Data(contentsOf: url)).compactMap(\.item)
    }
}
