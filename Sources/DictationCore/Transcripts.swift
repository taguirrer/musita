import AVFoundation
import Foundation

/// The meetings in the app's history, or the dictations, for another program to read. Never writes.
public struct HistoryLibrary {
    public enum Kind { case meetings, dictations }

    private let history: URL
    private let kind: Kind

    /// - Parameter history: the app's `History.json`.
    public init(history: URL, of kind: Kind) {
        self.history = history
        self.kind = kind
    }

    /// Newest first.
    public func all() throws -> [Dictation] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items: [Dictation] = try SavedList.peek(history, decoder)
        return items.filter { ($0.isMeeting == true) == (kind == .meetings) }.sorted { $0.date > $1.date }
    }

    /// Those between two moments whose text has every word of `query`, in any order, case or accents.
    /// - Parameter app: part of the name of the app dictated into.
    public func find(_ query: String = "", app: String = "", since: Date? = nil, until: Date? = nil) throws -> [Dictation] {
        let words = Self.words(query)
        return try all().filter { item in
            if let since, item.date < since { return false }
            if let until, item.date >= until { return false }
            if !app.isEmpty, item.app?.range(of: app, options: Self.loosely) == nil { return false }
            return words.allSatisfy { item.text.range(of: $0, options: Self.loosely) != nil }
        }
    }

    /// The text around the first word of `query` found, or how the text starts.
    public static func excerpt(of text: String, around query: String = "", length: Int = 200) -> String {
        let found = words(query).lazy.compactMap { text.range(of: $0, options: loosely)?.lowerBound }.first ?? text.startIndex
        let start = text.index(found, offsetBy: -length / 2, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
        let piece = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + piece + (end < text.endIndex ? "…" : "")
    }

    private static let loosely: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    private static func words(_ query: String) -> [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }
}

/// A long text in parts: assistants cut off a tool's answer when it is too long, without
/// saying what is missing.
public struct TextPage: Equatable {
    public static let length = 20_000

    public let text: String
    public let start: Int
    public let end: Int
    public let total: Int
    public var hasMore: Bool { end < total }

    /// The part of `whole` from the character at `offset`. It ends between lines, so the next one
    /// starts with its time; between words where a line is too long for that.
    public init(of whole: String, from offset: Int, length: Int = TextPage.length) {
        total = whole.count
        start = min(max(0, offset), total)
        let from = whole.index(whole.startIndex, offsetBy: start)
        var to = whole.index(from, offsetBy: length, limitedBy: whole.endIndex) ?? whole.endIndex
        if to < whole.endIndex {
            let part = whole[from..<to], half = whole.index(from, offsetBy: length / 2)
            let line = part.lastIndex(where: \.isNewline).flatMap { $0 >= half ? $0 : nil }
            if let cut = line ?? part.lastIndex(where: \.isWhitespace), cut > from { to = whole.index(after: cut) }
        }
        text = String(whole[from..<to])
        end = start + text.count
    }
}

/// The audio and video files Musita can transcribe, found the way people refer to them.
public enum AudioFiles {
    /// What macOS decodes. WebM and Matroska aren't among it.
    static let extensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "aifc", "caf", "flac", "ogg", "oga", "opus",
                                          "aac", "amr", "3gp", "m4b", "mp4", "m4v", "mov"]

    /// Those in a folder (not in the ones inside it), the last to arrive first.
    public static func list(in folder: URL, matching query: String = "") throws -> [URL] {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .contentModificationDateKey]
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            .filter { url in
                extensions.contains(url.pathExtension.lowercased())
                    && query.split(whereSeparator: \.isWhitespace).allSatisfy {
                        url.lastPathComponent.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    }
            }
            .map { ($0, arrival(of: $0)) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// Whether it is a video with no sound, as most screen recordings are: nothing is wrong with
    /// the file, there is just nothing in it to transcribe.
    public static func isSilentVideo(_ url: URL) -> Bool {
        let asset = AVURLAsset(url: url), done = DispatchSemaphore(value: 0)
        let found = Found()
        Task.detached {
            if let tracks = try? await asset.load(.tracks) {
                found.isSilent = tracks.contains { $0.mediaType == .video } && !tracks.contains { $0.mediaType == .audio }
            }
            done.signal()
        }
        done.wait()
        return found.isSilent
    }

    /// Written before the signal and read after it.
    private final class Found: @unchecked Sendable { var isSilent = false }

    public static func arrival(of url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
        return values?.addedToDirectoryDate ?? values?.contentModificationDate ?? .distantPast
    }

    /// The file or folder a path means: absolute, from the home folder, a `file:` URL, or just a
    /// name, looked for in `folder`.
    public static func resolve(_ path: String, in folder: URL) -> URL {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.lowercased().hasPrefix("file:"), let url = URL(string: path), url.isFileURL { return url.standardizedFileURL }
        let expanded = (path as NSString).expandingTildeInPath
        return (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : folder.appendingPathComponent(expanded)).standardizedFileURL
    }
}
