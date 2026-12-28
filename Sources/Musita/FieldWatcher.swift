import AppKit
import ApplicationServices
import DictationCore

/// Watches the text field dictations were pasted into, to see what the user then fixes by
/// hand. It reads the field through Accessibility once a second and when Return is pressed
/// (chat apps empty the field on send), keeps for each dictation the last reading that still
/// holds it, and when the user moves on compares those with what was pasted.
///
/// A message is often several dictations, checked over once at the end: every dictation
/// pasted into the same field is followed until the message is sent, the user types in
/// another field, or the field sits untouched for a long while.
///
/// What it reads stays in memory and is dropped when the watch ends; only the corrected words
/// leave this class. Password fields are never read. Apps that don't expose their text fields
/// (terminals, some web apps) simply teach nothing.
final class FieldWatcher {
    /// The words the user fixed in the dictations watched last. Comes after `onReviewed`.
    var onFinished: (_ findings: [EditWatch.Finding]) -> Void = { _ in }
    /// The watch on one dictation is over: the user had it in front of them and fixed these
    /// words, often none, and maybe changed others in a way that can't be told from a rewording.
    var onReviewed: (_ id: UUID, _ edits: EditDiff.Edits) -> Void = { _, _ in }

    /// How long a field is watched after its last paste or change.
    private static let longest: TimeInterval = 15 * 60

    private var element: AXUIElement?
    private var watch = EditWatch()
    private var lastRaw: String?
    private var holdsNow = false
    private var timer: Timer?
    private var lastActivity = Date()
    /// Return was pressed while watching: if the dictations then leave the field, it was sent.
    private var sawReturn = false

    /// A message is being watched: the user may still be fixing it.
    var isWatching: Bool { element != nil }

    /// Follows a dictation just pasted into the field that has the focus: along with those
    /// already pasted there, or alone if it went somewhere else. Says whether the field could
    /// be read. `heard` is what the engine wrote.
    func begin(pasted text: String, heard: String, id: UUID? = nil) -> Bool {
        guard let focused = Self.focusedField() else { return false }
        if let element, !CFEqual(element, focused) { end() }
        // One word has nothing to anchor it, but needn't end the watch on the field.
        guard EditDiff.words(text).count >= 2 else { return true }
        if element == nil {
            element = focused
            sawReturn = false
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        lastActivity = Date()
        // The first reading waits for the next tick, for the paste to land.
        lastRaw = nil
        if let dropped = watch.add(EditWatch.Dictation(id: id, pasted: text, heard: heard,
                                                       isMisheardName: Speller.isMisheardName)) { report([dropped]) }
        return true
    }

    /// Return was pressed and hasn't reached the app yet: the last chance to read a message
    /// before it is sent.
    func returnPressed() {
        guard element != nil else { return }
        read()
        watch.returnPressed()
        sawReturn = true
    }

    /// A dictation is starting: takes a last look, and lets the field go if the user has
    /// moved to another one.
    func refresh() {
        guard element != nil else { return }
        tick()
    }

    /// Stops watching and reports what was learned.
    func end() {
        guard element != nil else { return }
        timer?.invalidate()
        timer = nil
        element = nil
        let dictations = watch.dictations
        watch = EditWatch()
        lastRaw = nil
        holdsNow = false
        report(dictations)
    }

    private func report(_ dictations: [EditWatch.Dictation]) {
        for dictation in dictations where dictation.lastGood != nil {
            if let id = dictation.id { onReviewed(id, dictation.edits) }
        }
        let findings = EditWatch.findings(in: dictations)
        if !findings.isEmpty { onFinished(findings) }
    }

    private func tick() {
        guard let element else { return }
        // Still the same field? Typing elsewhere ends the watch.
        if let focused = Self.focusedElement(), !CFEqual(focused, element) { return end() }
        let stillThere = read()
        // Sent: there is nothing more to see, and now is when to say what was learned.
        // Sent with the button, the field empties without a Return.
        if !stillThere, sawReturn || (isEmptied && watch.dictations.contains { $0.lastGood != nil }) { return end() }
        if Date().timeIntervalSince(lastActivity) > Self.longest { end() }
    }

    /// The last reading had no text in it.
    private var isEmptied: Bool { lastRaw.map { $0.allSatisfy(\.isWhitespace) } ?? false }

    /// Reads the field; says whether it still holds any of the dictations.
    @discardableResult
    private func read() -> Bool {
        guard let element, let value = Self.value(of: element) else { return false }
        guard value != lastRaw else { return holdsNow }
        lastRaw = value
        lastActivity = Date()
        holdsNow = watch.observe(value)
        return holdsNow
    }

    // MARK: Accessibility

    private static func focusedElement() -> AXUIElement? { FocusedElement.current(timeout: 0.15) }

    /// The focused element, if it is a text field whose contents may be read.
    private static func focusedField() -> AXUIElement? {
        guard let element = focusedElement() else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.15)  // a busy app must not hold up typing
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard subrole as? String != (kAXSecureTextFieldSubrole as String) else { return nil }
        return value(of: element) == nil ? nil : element
    }

    private static func value(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
