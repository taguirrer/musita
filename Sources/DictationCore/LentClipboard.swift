import AppKit

extension NSPasteboard {
    /// Empties it for something that stays on this Mac: macOS doesn't offer it on the user's other
    /// devices (Universal Clipboard). It lasts until something else is copied.
    public func clearForThisMac() { prepareForNewContents(with: .currentHostOnly) }
}

/// Borrows the clipboard for a paste: puts a text on it and gives the previous contents back
/// once the app in front has read the text.
///
/// ⌘V only asks the app to paste; a busy one reads the clipboard when it gets to it. Giving the
/// contents back after a fixed time made such an app paste what was there before the dictation,
/// so the text is handed over on request, and the request says that it has been read. If nobody
/// ever reads it, it stays.
public final class LentClipboard: NSObject, NSPasteboardItemDataProvider {
    private typealias Contents = [[NSPasteboard.PasteboardType: Data]]

    private struct Loan {
        let text: String
        let saved: Contents
        let start: Date
        /// The clipboard's change count with our text on it: any other means someone else wrote.
        var count = 0
        var isRead = false
    }

    private let pasteboard: NSPasteboard
    /// Written with what is given back, to tell it from a new copy.
    private let ownType: NSPasteboard.PasteboardType
    /// From the first read to giving the contents back: an app may read more than once, and
    /// something other than the app may have read first.
    private let grace: TimeInterval
    private var loan: Loan?

    /// The text was read, this long after it was lent.
    public var onRead: (TimeInterval) -> Void = { _ in }

    public init(_ pasteboard: NSPasteboard, ownType: NSPasteboard.PasteboardType, grace: TimeInterval = 0.6) {
        self.pasteboard = pasteboard
        self.ownType = ownType
        self.grace = grace
    }

    /// Puts `text` on the clipboard, with empty data for each of `markers`, until it is read.
    public func lend(_ text: String, markers: [NSPasteboard.PasteboardType]) {
        let saved: Contents
        if let loan, loan.count == pasteboard.changeCount {
            // The last text is still there: what the user copied is what was under it.
            saved = loan.saved
        } else {
            saved = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.reduce(into: [:]) { $0[$1] = item.data(forType: $1) }
            }
        }
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.string])
        for marker in markers { item.setData(Data(), forType: marker) }
        pasteboard.clearForThisMac()
        loan = Loan(text: text, saved: saved, start: Date())
        pasteboard.writeObjects([item])
        loan?.count = pasteboard.changeCount
    }

    public func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                           provideDataForType type: NSPasteboard.PasteboardType) {
        guard let current = loan else { return }
        item.setString(current.text, forType: type)
        guard !current.isRead else { return }
        loan?.isRead = true
        onRead(Date().timeIntervalSince(current.start))
        let count = current.count
        DispatchQueue.main.asyncAfter(deadline: .now() + grace) { [weak self] in self?.giveBack(count) }
    }

    private func giveBack(_ count: Int) {
        // Another text was lent meanwhile, and has its own turn.
        guard let current = loan, current.count == count else { return }
        loan = nil
        // Something else was copied meanwhile: leave that alone.
        guard pasteboard.changeCount == count else { return }
        pasteboard.clearForThisMac()
        let items = current.saved.map { contents in
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: type) }
            return item
        }
        items.first?.setData(Data(), forType: ownType)
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
