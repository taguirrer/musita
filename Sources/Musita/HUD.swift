import AppKit
import DictationCore

/// The pill at the bottom of the screen: a small capsule of clear glass under an even grey
/// film, whose edge bends what is behind (`PillLook.standard`).
/// Between dictations it is off the screen; while recording it shows bars that move with the voice (with
/// cancel and done buttons when hands-free); then three dots while transcribing, or a line of
/// text when something needs saying, or a few lines with a restyled dictation to pick. It never takes focus, so the text field being dictated
/// into keeps the cursor.
final class HUD {
    /// The pill was clicked: start a hands-free dictation, or finish the one running.
    var onClick: () -> Void = {}
    /// The ✕ of a hands-free dictation was clicked.
    var onCancel: () -> Void = {}
    /// Whether a look that has something between dictations (`PillLook.restsOnScreen`) may show
    /// it: not while Musita is switched off, nor during a meeting.
    var restsOnScreen = true { didSet { if mode.isResting { showIdle() } } }
    /// The tooltip of what is there between dictations.
    var hint = tr("Haz clic para dictar", "Click to dictate") {
        didSet {
            if look.usesNotch { island.toolTip = hint }
            if look.diameter != nil { content.toolTip = hint }
        }
    }

    private enum Mode: Equatable {
        /// Transcribing: three dots, and once it takes a while, a line saying it is still at it.
        /// An alert is a message with something to do about it, done by clicking the pill.
        case idle, recording(handsFree: Bool), busy(note: String?), message(String), offer(String), alert(String)
        /// A restyled dictation, and what the keys do with it.
        case choice(String, hint: String, runsOut: Bool)

        var isResting: Bool { self == .idle }
    }

    private static let height: CGFloat = 16
    private static let messageHeight: CGFloat = 17
    /// Taller than a message: this one is there to be clicked.
    private static let offerHeight: CGFloat = 21
    /// Before it has anything to show.
    private static let startSize = NSSize(width: 32, height: height)
    /// The widest the pill gets, showing a restyled dictation.
    private static let choiceWidth: CGFloat = 460

    private let panel: NSPanel
    private let content = PillContent()
    /// What holds `content`: glass where the system has it.
    private let capsule: NSView
    private let setCornerRadius: (CGFloat) -> Void
    private var mode = Mode.idle
    private var hideWork: DispatchWorkItem?
    /// What a click takes back while an offer is showing.
    private var onUndo: (() -> Void)?
    /// What a click picks while a restyled dictation is showing: the rewrite.
    private var onPick: (() -> Void)?
    /// What a click does while an alert is showing.
    private var onAlert: (() -> Void)?
    /// The recording an alert covers, to go back to once it is no longer true.
    private var coveredRecording: Mode?
    /// The last words heard, in a smaller capsule just over the pill (`Settings.livePreview`).
    private let captionPanel: Caption
    /// The look being tried out (`PillLook`), with what only it needs.
    private let look: PillLook
    private lazy var glow = PillGlow()
    private lazy var island = makeIsland()
    private var islandFrame = NSRect.zero
    /// A round button is wide open, with its cancel and done, for a moment when a hands-free
    /// dictation starts and while the pointer is on it.
    private var isOpen = false
    private var isUnderPointer = false
    private var closeWork: DispatchWorkItem?
    /// The floating button's centre while it is somewhere else than where it was left: being
    /// dragged, or out of the way of the text cursor.
    private var passingSpot: NSPoint?
    private var isDragged = false

    init(look: PillLook = .asked) {
        self.look = look
        captionPanel = Caption(look: look)
        content.bars.scale = look.isBig ? 1.6 : 1
        content.dots.halo = look.halo
        content.button = look.button
        if look.isMid { content.bars.spread(over: 7, halo: look.halo, steady: { look.reducesMotion }) }
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.startSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let root = NSView(frame: NSRect(origin: .zero, size: Self.startSize))
        if #available(macOS 26.0, *) {
            // Dark whatever the system's appearance, so the white bars always have a ground.
            let glass = NSGlassEffectView(frame: root.bounds)
            glass.appearance = NSAppearance(named: .darkAqua)
            glass.contentView = content
            capsule = glass
            setCornerRadius = { glass.cornerRadius = $0 }
        } else {
            let blur = NSVisualEffectView(frame: root.bounds)
            blur.appearance = NSAppearance(named: .darkAqua)
            blur.material = .hudWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.masksToBounds = true
            content.frame = blur.bounds
            content.autoresizingMask = [.width, .height]
            blur.addSubview(content)
            capsule = blur
            setCornerRadius = { blur.layer?.cornerRadius = $0 }
        }
        capsule.frame = root.bounds
        capsule.autoresizingMask = [.width, .height]
        root.addSubview(capsule)
        panel.contentView = root

        content.onClick = { [weak self] in self?.clicked() }
        content.onCancel = { [weak self] in self?.onCancel() }
        if look.showsGlow, !look.reducesMotion { content.bars.onStep = { [weak self] in self?.glow.follow($0) } }
        content.onLayout = { [weak self] in
            DispatchQueue.main.async { if let self, self.look.showsLens { GlassLens.sharpen(self.capsule, blur: self.look.blur(behindWords: !self.content.isWordless), saturation: self.look.saturation) } }
        }
        dress()
        // Reduce Transparency switched on or off while the app runs.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.dress()
            // AppKit takes its time to make the layers of the other glass.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.content.arrange() }
        }
        if look.diameter != nil { makeRound() }
    }

    /// Clear glass under its shade; or smoked, for who asks to see less through things.
    private func dress() {
        content.shade = look.shade
        if #available(macOS 26.0, *), let glass = capsule as? NSGlassEffectView { glass.dress(clear: look.showsClearGlass) }
        captionPanel.dress()
        content.arrange()
    }

    private func clicked() {
        if let undo = onUndo {
            onUndo = nil
            undo()
            flash(tr("No aprendido", "Not learned"), seconds: 1.3)
        } else if let pick = onPick {
            onPick = nil
            pick()
        } else if let alert = onAlert {
            onAlert = nil
            alert()
        } else {
            onClick()
        }
    }

    private func makeRound() {
        content.toolTip = hint
        content.onHover = { [weak self] inside in
            guard let self else { return }
            self.isUnderPointer = inside
            if self.mode.isResting { self.panel.alphaValue = self.restingAlpha }
            if inside != self.isOpen { self.setOpen(inside) }
        }
        guard look.place == .float else { return }
        content.onDrag = { [weak self] offset in
            guard let self, let screen = Self.screen else { return }
            self.isDragged = true
            let spot = self.passingSpot ?? PillSpots.spot(on: screen)
            self.passingSpot = NSPoint(x: spot.x + offset.width, y: spot.y + offset.height)
            self.captionPanel.show(nil, above: 0, centredOn: 0)
            let pill = self.panel.frame.offsetBy(dx: offset.width, dy: offset.height)
            self.panel.setFrameOrigin(pill.origin)
            if self.look.showsGlow { self.glow.move(to: pill) }
        }
        content.onDrop = { [weak self] in
            self?.isDragged = false
            guard let self, let spot = self.passingSpot,
                  let screen = NSScreen.screens.first(where: { $0.frame.contains(spot) }) ?? Self.screen else { return }
            PillSpots.leave(at: spot, on: screen)
        }
    }

    private func setOpen(_ open: Bool) {
        closeWork?.cancel()
        isOpen = open
        if case .recording(handsFree: true) = mode { show(mode) }
    }

    /// Leaves the line being written in sight: just under it, or over it at the foot of the screen.
    private func keepClear(of caret: NSRect) {
        guard case .recording = mode, let diameter = look.diameter, let screen = Self.screen else { return }
        let spot = passingSpot ?? PillSpots.spot(on: screen), reach = diameter / 2 + 8
        guard caret.insetBy(dx: -reach, dy: -reach).contains(spot) else { return }
        let below = caret.minY - reach
        passingSpot = NSPoint(x: spot.x, y: below - diameter / 2 > screen.visibleFrame.minY ? below : caret.maxY + reach)
        show(mode)
    }

    private func makeIsland() -> Island {
        let island = Island(look.place)
        island.onClick = { [weak self] in self?.clicked() }
        island.onCancel = { [weak self] in self?.onCancel() }
        // Nothing shows that the notch can be clicked, so it lights up under the pointer.
        island.onHover = { [weak self] inside in
            guard let self, self.mode.isResting else { return }
            self.light(around: self.islandFrame, strength: inside ? PillGlow.listening : PillGlow.off)
        }
        if look.showsGlow, !look.reducesMotion { island.onLoudness = { [weak self] in self?.glow.follow($0) } }
        // When the screens change, or go full screen, macOS takes windows out of the menu bar's
        // strip: 300 points down, in the middle of the page.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.island.isShowing, let showing = self.showing(for: self.mode), let screen = Self.screen else { return }
                self.show(showing, on: screen, animated: false)
            }
        }
        return island
    }

    // MARK: Where it goes

    private static var screen: NSScreen? { NSScreen.main ?? NSScreen.screens.first }

    /// What the island shows for `mode`; nil if it is for the pill, which has whatever has words.
    private func showing(for mode: Mode) -> Island.Showing? {
        guard look.usesNotch else { return nil }
        switch mode {
        case .idle: return .nothing
        case let .recording(handsFree): return handsFree ? .voiceAndButtons : .voice
        case .busy(note: nil): return .dots
        default: return nil
        }
    }

    private func light(around pill: NSRect, strength: Float? = nil) {
        guard look.showsGlow else { return }
        let usual = switch mode {
        case .recording: PillGlow.listening
        case .busy: PillGlow.working
        case .idle where look.usesNotch: PillGlow.off
        default: PillGlow.rest
        }
        glow.show(around: pill, strength: strength ?? usual, animated: !look.reducesMotion)
    }

    func showRecording(handsFree: Bool) {
        if case .recording = mode {} else {
            content.bars.reset()
            if look.usesNotch { island.resetBars() }
            if look.place == .float {
                passingSpot = nil
                Caret.find { [weak self] in self?.keepClear(of: $0) }
            }
        }
        if handsFree, look.diameter != nil {
            // Long enough to see that there is a cancel and a done.
            setOpen(true)
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isUnderPointer else { return }
                self.setOpen(false)
            }
            closeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        }
        show(.recording(handsFree: handsFree))
    }

    func level(_ level: Float) {
        content.bars.push(level)
        if look.usesNotch { island.push(level) }
    }

    /// After this long transcribing, the pill says so, so a long wait doesn't look like a hang.
    private static let patience: TimeInterval = 3
    private var busyTimer: Timer?

    /// Three dots; past `patience`, also how long it has been working on how much audio.
    func showTranscribing(audioSeconds: Double) {
        show(.busy(note: nil))
        let started = Date()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, case .busy = self.mode else { return }
            let waited = Date().timeIntervalSince(started)
            guard waited >= Self.patience else { return }
            self.show(.busy(note: tr("Transcribiendo \(Self.duration(audioSeconds)) de audio · \(Int(waited)) s", "Transcribing \(Self.duration(audioSeconds)) of audio · \(Int(waited)) s")), keepTimer: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        busyTimer = timer
    }

    /// "48 s", "2:05".
    private static func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return whole < 60 ? "\(whole) s" : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// A message that stays until something else is shown (⌘ + arrows through the clipboard).
    func hold(_ text: String) {
        caption(nil)
        show(.message(text))
    }

    /// Chat mode's state: words that stay, as they are now, until something else is shown.
    func status(_ text: String) { show(.message(text)) }

    /// The same with the dots of something under way.
    func wait(_ note: String) { show(.busy(note: note)) }

    /// Off the screen altogether: during a meeting, and while Musita is switched off.
    func hideAll() {
        busyTimer?.invalidate()
        busyTimer = nil
        hideWork?.cancel()
        onUndo = nil
        mode = .idle
        content.show(bars: false, dots: false, buttons: false, text: nil)
        takeAway()
        caption(nil)
    }

    private func takeAway() {
        panel.orderOut(nil)
        if look.usesNotch { island.hide() }
        if look.showsGlow { glow.hide() }
    }

    /// The words over the pill while recording; nil takes them away.
    func caption(_ text: String?) {
        let area = Self.screen?.visibleFrame ?? .zero
        if look.place == .float {
            let pill = panel.frame, over = pill.maxY + 5
            let y = over + captionPanel.height < area.maxY ? over : pill.minY - 5 - captionPanel.height
            return captionPanel.show(text, above: y, centredOn: pill.midX, within: area.insetBy(dx: 6, dy: 0))
        }
        // With the voice at the notch the words have the pill's place, unless it is there to say something.
        let pill = !look.usesNotch ? (look.lineHeight ?? Self.height) + 5 : showing(for: mode) == nil ? Self.offerHeight + 5 : 0
        let y = area.minY + 6 + pill
        captionPanel.show(text, above: y, centredOn: area.midX)
    }

    /// A message that goes away on its own.
    func flash(_ text: String, seconds: Double = 1.8) {
        show(.message(text))
        let work = DispatchWorkItem { [weak self] in self?.showIdle() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Says what was just done and gives a few seconds to take it back: a line under the
    /// words runs out, and a click on the pill before it does calls `undo`. Left alone, or
    /// overtaken by the next dictation, it stands.
    func offer(_ text: String, seconds: Double = 6, undo: @escaping () -> Void) {
        show(.offer(text))
        onUndo = undo
        content.countDown(seconds)
        let work = DispatchWorkItem { [weak self] in self?.showIdle() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Shows a dictation as restyled, up to a few lines, with `hint` underneath saying which
    /// key picks what. A click on the pill calls `pick`. It stays until something else is shown.
    /// - Parameter seconds: a line runs out in this long, as something happens then.
    func choose(_ text: String, hint: String, runsOutIn seconds: Double? = nil, pick: @escaping () -> Void) {
        show(.choice(text, hint: hint, runsOut: seconds != nil))
        onPick = pick
        if let seconds { content.countDown(seconds) }
    }

    /// Something is wrong and the user can do something about it: says so, with `action` on
    /// the right, and a click on the pill calls `perform`. Over a recording it stays until
    /// `endAlert`; otherwise it goes away after `seconds`.
    func alert(_ text: String, action: String, seconds: Double = 6, perform: @escaping () -> Void) {
        let recording: Mode? = if case .recording = mode { mode } else if case .alert = mode { coveredRecording } else { nil }
        show(.alert(text), action: action)
        onAlert = perform
        coveredRecording = recording
        guard recording == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.showIdle() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// The alert over a recording is no longer true: back to the bars.
    func endAlert() {
        guard case .alert = mode, let recording = coveredRecording else { return }
        show(recording)
    }

    /// Back to the resting state: off the screen, but for the looks that are a button to click.
    func showIdle() {
        guard restsOnScreen, look.restsOnScreen else {
            hideWork?.cancel()
            onUndo = nil
            onPick = nil
            onAlert = nil
            coveredRecording = nil
            mode = .idle
            content.show(bars: false, dots: false, buttons: false, text: nil)
            return takeAway()
        }
        show(.idle)
    }

    private func show(_ mode: Mode, keepTimer: Bool = false, action: String? = nil) {
        if !keepTimer {
            busyTimer?.invalidate()
            busyTimer = nil
        }
        hideWork?.cancel()
        onUndo = nil
        onPick = nil
        onAlert = nil
        coveredRecording = nil
        self.mode = mode
        if mode == .idle, !isDragged { passingSpot = nil }
        if let showing = showing(for: mode), let screen = Self.screen {
            content.show(bars: false, dots: false, buttons: false, text: nil)
            panel.orderOut(nil)
            return show(showing, on: screen, animated: !look.reducesMotion)
        }
        if look.usesNotch {
            island.hide()
            caption(nil)
        }

        let size = fill(action: action)
        let pill = frame(for: size)
        panel.setFrame(pill, display: true)
        setCornerRadius(PillContent.radius(of: size))
        content.frame = NSRect(origin: .zero, size: size)
        content.arrange()
        panel.alphaValue = mode == .idle ? restingAlpha : 1
        light(around: pill)
        panel.orderFrontRegardless()
    }

    private var restingAlpha: CGFloat {
        isUnderPointer || look.reducesTransparency ? 1 : 0.75
    }

    /// Where a pill of this size goes, on the screen with the app being dictated into: bottom
    /// centre, just above the Dock; or where the floating button is, widening towards the middle
    /// of the screen so that the button itself stays put.
    private func frame(for size: NSSize) -> NSRect {
        guard let screen = Self.screen else { return NSRect(origin: .zero, size: size) }
        let area = screen.visibleFrame
        guard look.place == .float, let diameter = look.diameter else {
            return NSRect(x: (area.midX - size.width / 2).rounded(), y: area.minY + 6, width: size.width, height: size.height)
        }
        let spot = passingSpot ?? PillSpots.spot(on: screen)
        let x = spot.x > area.midX ? spot.x + diameter / 2 - size.width : spot.x - diameter / 2
        return NSRect(x: min(max(x, area.minX + 4), area.maxX - 4 - size.width).rounded(),
                      y: min(max(spot.y - size.height / 2, area.minY + 4), area.maxY - 4 - size.height).rounded(),
                      width: size.width, height: size.height)
    }

    private func show(_ showing: Island.Showing, on screen: NSScreen, animated: Bool) {
        islandFrame = island.show(showing, from: look.root(on: screen), animated: animated)
        light(around: islandFrame)
    }

    /// Puts what `mode` shows in `content`.
    /// - Returns: the size it takes.
    private func fill(action: String?) -> NSSize {
        var size: NSSize
        switch mode {
        case .idle:
            // Only the floating button gets here: the rest are off the screen (`showIdle`).
            content.show(bars: false, dots: false, buttons: false, text: nil, mark: true)
            let diameter = look.diameter ?? 26
            size = NSSize(width: diameter, height: diameter)
        case let .recording(handsFree) where look.diameter != nil:
            let diameter = look.diameter ?? 0, isOpen = handsFree && isOpen
            content.show(bars: true, dots: false, buttons: isOpen, text: nil)
            size = NSSize(width: isOpen ? diameter + 48 : diameter, height: diameter)
        case let .recording(handsFree):
            content.show(bars: true, dots: false, buttons: handsFree, text: nil)
            size = NSSize(width: handsFree ? 72 : 46, height: Self.height)
            if look.isBig { size.width = handsFree ? 124 : 96 }
            if look.isMid { size.width = handsFree ? 88 : 58 }
        case let .busy(note):
            content.show(bars: false, dots: true, buttons: false, text: note)
            size = NSSize(width: note == nil ? 32 : min(content.textWidth + 34, 360), height: note == nil ? Self.height : Self.messageHeight)
        case let .message(text):
            content.show(bars: false, dots: false, buttons: false, text: text)
            size = NSSize(width: min(content.textWidth + 22, 360), height: Self.messageHeight)
        case let .offer(text):
            content.show(bars: false, dots: false, buttons: false, text: text, action: tr("Deshacer", "Undo"), countdown: true)
            size = NSSize(width: min(content.textWidth + content.actionWidth + 32, 460), height: Self.offerHeight)
        case let .choice(text, hint, runsOut):
            content.show(bars: false, dots: false, buttons: false, text: nil, countdown: runsOut, preview: text, footer: hint)
            size = content.previewSize(maxWidth: Self.choiceWidth)
        case let .alert(text):
            content.show(bars: false, dots: false, buttons: false, text: text, action: action, warning: true)
            size = NSSize(width: min(content.textWidth + content.actionWidth + content.warningWidth + 32, 460), height: Self.offerHeight)
        }

        // A round button only widens for what is one line.
        if let diameter = look.diameter, mode != .idle {
            if case .busy(note: nil) = mode { size.width = diameter }
        }
        if let height = look.lineHeight, mode != .idle { size.height = max(size.height, height) }
        return size
    }
}

/// What sits on the glass, all of it white, over a wash of black that keeps it readable on a
/// white page. Takes clicks without making the panel, or the app, active.
private final class PillContent: NSView {
    var onClick: () -> Void = {}
    var onCancel: () -> Void = {}

    /// The pointer came or went. Only a round button cares.
    var onHover: ((Bool) -> Void)? { didSet { trackPointer() } }
    var onLayout: () -> Void = {}
    /// Keeps white readable over smoked glass on a white page.
    static let wash = NSColor(white: 0.03, alpha: 0.56).cgColor
    /// Over clear glass, instead of the even wash.
    var shade: GlassShade? {
        didSet {
            oldValue?.removeFromSuperlayer()
            layer?.backgroundColor = shade == nil ? Self.wash : nil
            if let shade { layer?.insertSublayer(shade, at: 0) }
        }
    }
    /// Dragged this much further, and let go. With them a click counts when the button comes up.
    var onDrag: ((NSSize) -> Void)?
    var onDrop: () -> Void = {}
    private var grip: NSPoint?
    private var wasDragged = false

    let bars = LevelBars()
    /// The app's mark, on the floating button at rest.
    private let mark = NSImageView()
    let dots = BusyDots()
    private let label = NSTextField(labelWithString: "")
    /// What clicking the pill does, on its right: undo an offer, act on an alert.
    private let actionLabel = NSTextField(labelWithString: "")
    /// Leads an alert's words.
    private let warningIcon = NSImageView()
    /// A restyled dictation, over as many lines as it takes up to `previewLines`.
    private let preview = NSTextField(wrappingLabelWithString: "")
    /// Under the preview: which key picks what.
    private let footer = NSTextField(labelWithString: "")
    private static let previewLines = 5
    private static let previewFont = NSFont.systemFont(ofSize: 12)
    /// The time left to undo, or to say no, as a line that runs out.
    private let countdown = CALayer()
    /// How wide the buttons are.
    var button: CGFloat = 11 {
        didSet { for view in [cancelButton, doneButton] { view.symbolSize = button / 2 } }
    }
    /// Only bars or dots, so that what is behind can show sharp.
    var isWordless: Bool { label.isHidden && preview.isHidden }
    private let cancelButton = PillButton(.cancel)
    private let doneButton = PillButton(.done)

    // The cell's size, not the string's: a label keeps a little room around its text.
    var textWidth: CGFloat { ceil(label.cell?.cellSize.width ?? 0) }
    var actionWidth: CGFloat { ceil(actionLabel.cell?.cellSize.width ?? 0) }
    var warningWidth: CGFloat { warningIcon.isHidden ? 0 : 15 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Self.wash
        label.alignment = .center
        // The system's small size, in the weight it gives words on glass; the figures all as
        // wide, so that the seconds going by don't move the words.
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        cancelButton.action = { [weak self] in self?.onCancel() }
        doneButton.action = { [weak self] in self?.onClick() }
        actionLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        actionLabel.textColor = .white
        actionLabel.alignment = .right
        warningIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        warningIcon.contentTintColor = .systemYellow
        preview.font = Self.previewFont
        preview.textColor = .white
        preview.maximumNumberOfLines = Self.previewLines
        // Wraps by word; past the last line allowed, the last one ends in "…".
        preview.lineBreakMode = .byWordWrapping
        preview.cell?.truncatesLastVisibleLine = true
        footer.font = .systemFont(ofSize: 10, weight: .medium)
        footer.textColor = NSColor(white: 1, alpha: 0.85)
        footer.lineBreakMode = .byTruncatingTail
        countdown.backgroundColor = NSColor(white: 1, alpha: 0.85).cgColor
        countdown.cornerRadius = 0.75
        countdown.anchorPoint = CGPoint(x: 0, y: 0.5)
        countdown.isHidden = true
        layer?.addSublayer(countdown)
        mark.image = Self.markImage
        for view in [bars, mark, dots, label, actionLabel, warningIcon, preview, footer, cancelButton, doneButton] as [NSView] {
            view.isHidden = true
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(bars showBars: Bool, dots showDots: Bool, buttons: Bool, text: String?, action: String? = nil,
              countdown showCountdown: Bool = false, warning: Bool = false,
              preview previewText: String? = nil, footer footerText: String? = nil, mark showMark: Bool = false) {
        mark.isHidden = !showMark
        bars.isAnimating = showBars
        dots.isAnimating = showDots
        cancelButton.isHidden = !buttons
        doneButton.isHidden = !buttons
        label.stringValue = text ?? ""
        actionLabel.stringValue = action ?? ""
        label.isHidden = text == nil
        actionLabel.isHidden = action == nil
        warningIcon.isHidden = !warning
        countdown.removeAllAnimations()
        countdown.isHidden = !showCountdown
        preview.stringValue = previewText ?? ""
        preview.isHidden = previewText == nil
        footer.stringValue = footerText ?? ""
        footer.isHidden = footerText == nil
    }

    private static let previewPadding = (x: CGFloat(14), top: CGFloat(10), gap: CGFloat(5), bottom: CGFloat(9))
    private static let footerHeight: CGFloat = 13

    /// The pill's size for the preview and footer now set: as narrow as the text allows, up to
    /// `maxWidth`, and as tall as its lines.
    func previewSize(maxWidth: CGFloat) -> NSSize {
        let pad = Self.previewPadding
        let footerWidth = ceil(footer.cell?.cellSize.width ?? 0)
        let oneLine = ceil(preview.cell?.cellSize.width ?? 0)
        let inner = min(max(oneLine, footerWidth), maxWidth - pad.x * 2)
        let textHeight = ceil(preview.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 10_000)).height ?? 15)
        let lineHeight = ceil(Self.previewFont.ascender - Self.previewFont.descender + Self.previewFont.leading)
        let height = min(textHeight, lineHeight * CGFloat(Self.previewLines) + 2)
        return NSSize(width: inner + pad.x * 2, height: pad.top + height + pad.gap + Self.footerHeight + pad.bottom)
    }

    /// Starts the line running out, from the full width to nothing in `seconds`.
    func countDown(_ seconds: Double) {
        let run = CABasicAnimation(keyPath: "bounds.size.width")
        run.fromValue = countdown.bounds.width
        run.toValue = 0
        run.duration = seconds
        run.fillMode = .forwards
        run.isRemovedOnCompletion = false
        countdown.add(run, forKey: "run")
    }

    /// Round ends, for anything of one line; more lines would look like a lozenge.
    static func radius(of size: NSSize) -> CGFloat { size.height <= 34 ? size.height / 2 : 16 }

    /// A voice that trails off into a dot, as on the app's icon.
    private static let markImage = NSImage(size: NSSize(width: 15, height: 10), flipped: false) { bounds in
        for (index, height) in [6, 10, 5, 8, 1.5].enumerated() {
            NSColor(white: 1, alpha: index == 4 ? 0.6 : 0.95).setFill()
            NSBezierPath(roundedRect: NSRect(x: CGFloat(index) * 3.25, y: bounds.midY - height / 2, width: 1.5, height: height), xRadius: 0.75, yRadius: 0.75).fill()
        }
        return true
    }

    /// Lays the parts out in the current bounds.
    func arrange() {
        layer?.cornerRadius = Self.radius(of: bounds.size)
        layer?.cornerCurve = bounds.height > 34 ? .continuous : .circular
        mark.frame = bounds
        shade?.fill(bounds, radius: Self.radius(of: bounds.size), forBars: !bars.isHidden && bars.isSpread)
        onLayout()
        if !preview.isHidden {
            let pad = Self.previewPadding
            footer.frame = NSRect(x: pad.x, y: pad.bottom, width: bounds.width - pad.x * 2, height: Self.footerHeight)
            let top = pad.bottom + Self.footerHeight + pad.gap
            preview.frame = NSRect(x: pad.x, y: top, width: bounds.width - pad.x * 2, height: bounds.height - top - pad.top)
            placeCountdown(inset: pad.x)
            return
        }
        let edge = (bounds.height - button) / 2
        cancelButton.frame = NSRect(x: edge, y: edge, width: button, height: button)
        doneButton.frame = NSRect(x: bounds.width - edge - button, y: edge, width: button, height: button)
        let side: CGFloat = cancelButton.isHidden ? 8 : edge + button + 4
        // In a circle the bars keep clear of the edge all round.
        bars.frame = bars.isSpread ? bounds : bounds.height > 26 && bounds.width > bounds.height ? bounds.insetBy(dx: cancelButton.isHidden ? 20 : side + 6, dy: 8) : bounds.width == bounds.height ? bounds.insetBy(dx: bounds.width * 0.2, dy: bounds.height * 0.22) : bounds.insetBy(dx: side, dy: 2.5)
        dots.frame = bounds
        label.frame = NSRect(x: 7, y: (bounds.height - 14) / 2, width: bounds.width - 14, height: 14)
        if !dots.isHidden, !label.isHidden {
            // Still working: the dots lead, the words follow.
            dots.frame = NSRect(x: 6, y: 0, width: 18, height: bounds.height)
            label.frame = NSRect(x: 24, y: (bounds.height - 14) / 2, width: bounds.width - 31, height: 14)
        }
        guard !actionLabel.isHidden else { return }
        // Words on the left (after the warning sign, for an alert), the action on the right,
        // and for an offer the line along the foot between the capsule's round ends.
        actionLabel.frame = NSRect(x: bounds.width - 11 - actionWidth, y: (bounds.height - 14) / 2 + 0.5, width: actionWidth, height: 14)
        let left = 11 + warningWidth
        warningIcon.frame = NSRect(x: 11, y: (bounds.height - 12) / 2, width: 12, height: 12)
        label.frame = NSRect(x: left, y: (bounds.height - 14) / 2 + 0.5, width: actionLabel.frame.minX - left - 8, height: 14)
        placeCountdown(inset: bounds.height / 2)
    }

    private func placeCountdown(inset: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        countdown.bounds = CGRect(x: 0, y: 0, width: bounds.width - inset * 2, height: 1.5)
        countdown.position = CGPoint(x: inset, y: 2.5)
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard onDrag != nil else { return onClick() }
        grip = NSEvent.mouseLocation
        wasDragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let onDrag, let from = grip else { return }
        let to = NSEvent.mouseLocation
        // A hand that trembles on a click isn't dragging.
        guard wasDragged || hypot(to.x - from.x, to.y - from.y) > 4 else { return }
        wasDragged = true
        // Whole points, as windows move by them: rounding each step would leave it behind the pointer.
        let step = NSSize(width: (to.x - from.x).rounded(), height: (to.y - from.y).rounded())
        grip = NSPoint(x: from.x + step.width, y: from.y + step.height)
        onDrag(step)
    }

    override func mouseUp(with event: NSEvent) {
        guard onDrag != nil, grip != nil else { return }
        grip = nil
        if wasDragged { onDrop() } else { onClick() }
    }

    private func trackPointer() {
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    /// The buttons are too small to aim at, so each answers for its end of the pill.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, frame.contains(point) else { return nil }
        guard !cancelButton.isHidden else { return self }
        let x = convert(point, from: superview).x
        return x < bounds.width * 0.3 ? cancelButton : x > bounds.width * 0.7 ? doneButton : self
    }
}

/// A round button on the pill.
final class PillButton: NSView {
    var action: () -> Void = {}
    var symbolSize: CGFloat { didSet { image = Self.symbol(kind, size: symbolSize); needsDisplay = true } }
    private let kind: Kind
    private var image: NSImage?
    private let fill: NSColor
    private let ink: NSColor

    enum Kind { case cancel, done }

    init(_ kind: Kind, symbolSize: CGFloat = 5.5) {
        let help = kind == .cancel ? tr("Cancelar", "Cancel") : tr("Terminar y pegar", "Finish and paste")
        (self.kind, self.symbolSize) = (kind, symbolSize)
        image = Self.symbol(kind, size: symbolSize)
        fill = kind == .cancel ? NSColor(white: 1, alpha: 0.24) : .white
        ink = kind == .cancel ? .white : .black
        super.init(frame: .zero)
        toolTip = help
        setAccessibilityLabel(help)
    }

    private static func symbol(_ kind: Kind, size: CGFloat) -> NSImage? {
        // Tiny, it takes the heaviest strokes to be seen; from 7 points on, the system's own weight.
        NSImage(systemSymbolName: kind == .cancel ? "xmark" : "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: size < 7 ? .heavy : .bold))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { action() }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        guard let image else { return }
        let size = image.size
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        // Template symbols draw black; paint them through a mask in the colour wanted.
        guard let context = NSGraphicsContext.current?.cgContext,
              let mask = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        context.saveGState()
        context.clip(to: rect, mask: mask)
        context.setFillColor(ink.cgColor)
        context.fill(rect)
        context.restoreGState()
    }
}

/// The voice as a row of thin white bars, tallest in the middle. They follow how loud the
/// voice is right now rather than scrolling its history, and each keeps a little motion of its
/// own, so they are lively at any microphone gain; in silence they settle into dots.
final class LevelBars: NSView {
    /// Bigger bars, for a bigger pill.
    var scale: CGFloat = 1
    private var width: CGFloat { isSpread ? 1.6 : 1.5 * scale }
    private var gap: CGFloat { isSpread ? 3.6 : 2 * scale }
    private static let frameRate = 30.0
    /// A few bars further apart, so that the light round each can be seen.
    private(set) var isSpread = false
    private static let tallest: CGFloat = 11
    private var halo: BarHalo?
    private var fixedCount: Int?
    private var isSteady: () -> Bool = { false }

    /// - Parameter steady: the light doesn't follow the voice.
    func spread(over count: Int, halo: BarHalo?, steady: @escaping () -> Bool) {
        (isSpread, fixedCount, self.halo, isSteady) = (true, count, halo, steady)
    }

    var isAnimating = false {
        didSet {
            guard isAnimating != oldValue else { return }
            isHidden = !isAnimating
            timer?.invalidate()
            timer = nil
            guard isAnimating else { return }
            let timer = Timer(timeInterval: 1 / Self.frameRate, repeats: true) { [weak self] _ in self?.step() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    /// Told how loud the voice is, at each frame.
    var onStep: ((CGFloat) -> Void)?
    /// How loud the voice is now, 0...1 of the loudest heard lately.
    private var loudness: CGFloat = 0
    /// The loudest heard lately, so a quiet microphone still fills the pill.
    private var ceiling: CGFloat = 0.45
    /// Each bar's height as drawn, 0...1, easing towards where the voice puts it.
    private var heights = [CGFloat](repeating: 0, count: 32)
    private var clock = 0.0
    private var timer: Timer?

    func reset() {
        loudness = 0
        ceiling = 0.45
        heights = [CGFloat](repeating: 0, count: heights.count)
        needsDisplay = true
    }

    /// Takes the RMS level of the latest slice of audio.
    func push(_ level: Float) {
        // In decibels, as loudness is heard: -55 dBFS (a quiet room) is nothing, -12 is full.
        let decibels = 20 * log10(max(CGFloat(level), 0.000_001))
        let value = min(1, max(0, (decibels + 55) / 43))
        ceiling = max(ceiling * 0.997, value, 0.45)
        loudness = value < 0.14 ? 0 : pow(value / ceiling, 1.6)
    }

    private var count: Int {
        fixedCount ?? max(1, min(heights.count, Int((bounds.width + gap) / (width + gap))))
    }

    private func step() {
        clock += 1 / Self.frameRate
        onStep?(loudness)
        let count = count
        for index in 0..<count {
            let position = count > 1 ? Double(index) / Double(count - 1) : 0.5
            let envelope = 0.4 + 0.6 * sin(.pi * position)
            let wobble = 0.55 + 0.45 * sin(clock * (9 + Double(index % 5) * 2.3) + Double(index) * 1.7)
            let target = loudness * CGFloat(envelope * wobble)
            // Up fast, down slower, like a level meter.
            heights[index] += (target - heights[index]) * (target > heights[index] ? 0.6 : 0.25)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let count = count
        let used = CGFloat(count) * (width + gap) - gap
        let left = bounds.midX - used / 2
        let tallest = isSpread ? Self.tallest : bounds.height
        let bars = (0..<count).map { index in
            let height = max(width, heights[index] * tallest)
            return NSRect(x: left + CGFloat(index) * (width + gap), y: bounds.midY - height / 2, width: width, height: height)
        }
        if let halo {
            let isSteady = isSteady()
            for (index, bar) in bars.enumerated() { halo.draw(around: bar, strength: isSteady ? 0.7 : 0.45 + 0.55 * min(1, heights[index] * 1.6)) }
        }
        NSColor.white.setFill()
        for bar in bars {
            NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }
}

/// Three dots taking turns, while the model works.
final class BusyDots: NSView {
    var halo: BarHalo?
    var isAnimating = false {
        didSet {
            guard isAnimating != oldValue else { return }
            isHidden = !isAnimating
            timer?.invalidate()
            timer = nil
            guard isAnimating else { return }
            let timer = Timer(timeInterval: 0.28, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.phase = (self.phase + 1) % 3
                self.needsDisplay = true
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private var timer: Timer?
    private var phase = 0

    override func draw(_ dirtyRect: NSRect) {
        let size: CGFloat = 2.5, gap: CGFloat = halo == nil ? 2.5 : 4
        let left = bounds.midX - (size * 3 + gap * 2) / 2
        for index in 0..<3 {
            let dot = NSRect(x: left + CGFloat(index) * (size + gap), y: bounds.midY - size / 2, width: size, height: size)
            halo?.draw(around: dot, strength: index == phase ? 1 : 0.3)
            NSColor.white.withAlphaComponent(index == phase ? 1 : 0.4).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

/// The last words heard, white on the same dark glass as the pill, floating just above it.
/// Clicks go through it.
private final class Caption {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private let capsule: NSView
    private let setCornerRadius: (CGFloat) -> Void
    let height: CGFloat
    private var shade: GlassShade?
    private let wash = NSView()
    private let look: PillLook

    init(look: PillLook) {
        height = look.isBig ? 30 : look.isMid ? 22 : 20
        self.look = look
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        label.font = .systemFont(ofSize: look.isBig ? 14 : look.isMid ? 12 : 11.5, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingHead
        wash.wantsLayer = true
        wash.addSubview(label)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.appearance = NSAppearance(named: .darkAqua)
            glass.contentView = wash
            capsule = glass
            setCornerRadius = { [wash] radius in
                glass.cornerRadius = radius
                wash.layer?.cornerRadius = radius
            }
        } else {
            let blur = NSVisualEffectView()
            blur.appearance = NSAppearance(named: .darkAqua)
            blur.material = .hudWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.masksToBounds = true
            wash.autoresizingMask = [.width, .height]
            blur.addSubview(wash)
            capsule = blur
            setCornerRadius = { [wash] radius in
                blur.layer?.cornerRadius = radius
                wash.layer?.cornerRadius = radius
            }
        }
        panel.contentView = capsule
        dress()
    }

    /// As the pill (see `HUD.dress`).
    func dress() {
        shade?.removeFromSuperlayer()
        shade = look.shade
        wash.layer?.backgroundColor = shade == nil ? PillContent.wash : nil
        if let shade {
            wash.layer?.insertSublayer(shade, at: 0)
            shade.fill(wash.bounds, radius: height / 2)
        }
        if #available(macOS 26.0, *), let glass = capsule as? NSGlassEffectView { glass.dress(clear: look.showsClearGlass) }
    }

    /// - Parameter area: what it has to stay inside of, from side to side.
    func show(_ text: String?, above y: CGFloat, centredOn x: CGFloat, within area: NSRect? = nil) {
        guard let text, !text.isEmpty else { return panel.orderOut(nil) }
        label.stringValue = text
        let width = min(ceil(label.cell?.cellSize.width ?? 0) + 22, 420)
        let size = NSSize(width: width, height: height)
        var left = x - width / 2
        if let area { left = max(area.minX, min(left, area.maxX - width)) }
        panel.setFrame(NSRect(x: left.rounded(), y: y, width: width, height: size.height), display: true)
        capsule.frame = NSRect(origin: .zero, size: size)
        wash.frame = capsule.bounds
        let labelHeight: CGFloat = height > 22 ? 17 : height > 20 ? 15 : 14
        shade?.fill(wash.bounds, radius: size.height / 2)
        label.frame = NSRect(x: 9, y: (size.height - labelHeight) / 2, width: width - 18, height: labelHeight)
        setCornerRadius(size.height / 2)
        panel.orderFrontRegardless()
        if look.showsLens { DispatchQueue.main.async { [capsule, look] in GlassLens.sharpen(capsule, blur: look.blur(behindWords: true), saturation: look.saturation) } }
    }
}

@available(macOS 26.0, *)
extension NSGlassEffectView {
    /// Clear, to go under a `GlassShade`; or smoked.
    func dress(clear: Bool) {
        style = clear ? .clear : .regular
        tintColor = clear ? nil : NSColor(white: 0.04, alpha: 0.5)
    }
}
