import Foundation

/// The app was called Susurro until version 0.9. Whoever had it then keeps what it had: this
/// moves its folder and its settings to the new name, once.
public enum FormerName {
    public static let bundleID = "io.github.taguirrer.susurro"
    /// How it was called in the assistants' files, and the program they started.
    public static let server = "susurro"
    public static let serverProgram = "susurro-mcp"

    /// Moves the folder `old` to `new` and leaves a link where it was: what is inside (Python, for
    /// the training) and the user's own settings may name it by its old path.
    /// - Returns: whether it moved. It doesn't if there is nothing to move or `new` is already there.
    @discardableResult
    public static func moveFolder(from old: URL, to new: URL) throws -> Bool {
        let files = FileManager.default
        // Of the link itself, not of what it points to.
        guard let type = try? files.attributesOfItem(atPath: old.path)[.type] as? FileAttributeType, type == .typeDirectory,
              (try? files.attributesOfItem(atPath: new.path)) == nil else { return false }
        try files.moveItem(at: old, to: new)
        try? files.createSymbolicLink(atPath: old.path, withDestinationPath: new.lastPathComponent)
        return true
    }

    /// Copies the settings `old` that `defaults` doesn't have yet. Those already there are newer.
    public static func copySettings(_ old: [String: Any], to defaults: UserDefaults, domain: String) {
        let present = defaults.persistentDomain(forName: domain) ?? [:]
        for (key, value) in old where present[key] == nil { defaults.set(value, forKey: key) }
    }
}
