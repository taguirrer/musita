import AppKit
import DictationCore

/// A notice about a call, or a question an assistant raises, at the top of the screen: the app's icon, what is happening and a
/// button. Larger than the pill, and up there, because nobody looks at the Dock on joining a
/// call. It stays until it is answered or taken back, can be dragged out of the way, and never
/// takes focus.
final class CallBanner {
    private static let height: CGFloat = 54
    /// Below the menu bar, with room for the notice other apps put at the top on a call (Notion's).
    private let top: CGFloat

    private let panel: NSPanel
    private let content: BannerContent
    private let capsule: NSView
    /// The pill's glass, so that the two are seen to be the same app.
    private let look = PillLook.asked

    var isShowing: Bool { panel.isVisible }

    /// - Parameter widestText: longer lines than this are cut.
    init(top: CGFloat = 88, widestText: CGFloat = 300) {
        self.top = top
        content = BannerContent(widestText: widestText)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: Self.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        let radius = Self.height / 2
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.appearance = NSAppearance(named: .darkAqua)
            glass.cornerRadius = radius
            glass.contentView = content
            capsule = glass
        } else {
            let blur = NSVisualEffectView()
            blur.appearance = NSAppearance(named: .darkAqua)
            blur.material = .hudWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = radius
            blur.layer?.masksToBounds = true
            blur.addSubview(content)
            capsule = blur
        }
        content.layer?.cornerRadius = radius
        panel.contentView = capsule
        dress()
        // Reduce Transparency switched on or off while the app runs.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.dress()
            // AppKit takes its time to make the layers of the other glass.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.sharpen() }
        }
    }

    /// As the pill (see `HUD.dress`).
    private func dress() {
        content.shade = look.shade
        if #available(macOS 26.0, *), let glass = capsule as? NSGlassEffectView { glass.dress(clear: look.showsClearGlass) }
    }

    private func sharpen() {
        guard look.showsLens else { return }
        GlassLens.sharpen(capsule, blur: look.blur(behindWords: true), saturation: look.saturation)
    }

    /// - Parameters:
    ///   - app: the path of the call's app, for its icon; nil if it isn't known.
    ///   - countdown: a line runs out in this many seconds, as something happens then.
    ///   - refusal: what the button to refuse says.
    ///   - dismiss: that button was clicked, which hides the notice; without it there is none.
    ///   - perform: the button was clicked. The notice stays until `hide()`.
    func show(_ title: String, _ detail: String, app: String?, action: String, countdown: Double? = nil,
              refusal: String = "✕", dismiss: (() -> Void)? = nil, perform: @escaping () -> Void) {
        let icon = app.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSImage(systemSymbolName: "phone.fill", accessibilityDescription: nil)
        content.set(title: title, detail: detail, icon: icon, action: action, refusal: dismiss == nil ? nil : refusal)
        content.onAction = perform
        content.onClose = { [weak self] in
            self?.hide()
            dismiss?()
        }
        let size = NSSize(width: content.width, height: Self.height)
        let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(origin: .zero, size: size)
        panel.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: area.maxY - top - size.height,
                              width: size.width, height: size.height), display: true)
        capsule.frame = NSRect(origin: .zero, size: size)
        content.frame = capsule.bounds
        content.arrange()
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in self?.sharpen() }
        if let countdown { content.countDown(countdown) }
    }

    func hide() { panel.orderOut(nil) }
}

private final class BannerContent: NSView {
    var onAction: () -> Void = {}
    var onClose: () -> Void = {}

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let button = BannerButton(fill: .white, ink: .black)
    private let close = BannerButton(fill: NSColor(white: 0, alpha: 0.22), ink: .white)
    private var closeSize = NSSize.zero
    private let countdown = CALayer()
    private let widestText: CGFloat
    /// What lies over clear glass; without it, the wash that smokes the other one.
    var shade: GlassShade? {
        didSet {
            oldValue?.removeFromSuperlayer()
            layer?.backgroundColor = shade == nil ? NSColor(white: 0.03, alpha: 0.56).cgColor : nil
            guard let shade else { return }
            layer?.insertSublayer(shade, at: 0)
            shade.fill(bounds, radius: bounds.height / 2)
        }
    }

    init(widestText: CGFloat) {
        self.widestText = widestText
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white
        // White as well: over a white page the glass is a middle grey, where a greyer line is lost.
        detail.font = .systemFont(ofSize: 11, weight: .medium)
        detail.textColor = .white
        icon.contentTintColor = .white
        icon.imageScaling = .scaleProportionallyUpOrDown
        button.onClick = { [weak self] in self?.onAction() }
        close.onClick = { [weak self] in self?.onClose() }
        countdown.backgroundColor = NSColor(white: 1, alpha: 0.85).cgColor
        countdown.anchorPoint = .zero
        for view in [icon, title, detail, button, close] as [NSView] {
            addSubview(view)
        }
        for label in [title, detail] { label.lineBreakMode = .byTruncatingTail }
        layer?.addSublayer(countdown)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(title: String, detail: String, icon: NSImage?, action: String, refusal: String?) {
        self.title.stringValue = title
        self.detail.stringValue = detail
        self.icon.image = icon
        button.title = action
        close.isHidden = refusal == nil
        close.title = refusal ?? ""
        let isCross = refusal == "✕"
        close.toolTip = isCross ? tr("Cerrar", "Dismiss") : nil
        if isCross { close.setAccessibilityLabel(tr("Cerrar", "Dismiss")) }
        closeSize = isCross ? NSSize(width: 22, height: 22) : NSSize(width: close.width, height: 28)
        countdown.removeAllAnimations()
        countdown.isHidden = true
    }

    // The cell's size, not the string's: a label keeps a little room around its text.
    private var textWidth: CGFloat {
        min(max(ceil(title.cell?.cellSize.width ?? 0), ceil(detail.cell?.cellSize.width ?? 0)), widestText)
    }

    var width: CGFloat { 16 + 32 + 10 + textWidth + 18 + button.width + (close.isHidden ? 13 : 8 + closeSize.width + 14) }

    func arrange() {
        let middle = bounds.midY
        shade?.fill(bounds, radius: bounds.height / 2)
        icon.frame = NSRect(x: 16, y: middle - 16, width: 32, height: 32)
        title.frame = NSRect(x: 58, y: middle, width: textWidth, height: 17)
        detail.frame = NSRect(x: 58, y: middle - 16, width: textWidth, height: 15)
        button.frame = NSRect(x: 58 + textWidth + 18, y: middle - 14, width: button.width, height: 28)
        close.frame = NSRect(x: button.frame.maxX + 8, y: middle - closeSize.height / 2, width: closeSize.width, height: closeSize.height)
    }

    /// Runs a line out along the bottom in `seconds`.
    func countDown(_ seconds: Double) {
        let inset = bounds.height / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        countdown.isHidden = false
        countdown.frame = NSRect(x: inset, y: 3, width: bounds.width - inset * 2, height: 1.5)
        CATransaction.commit()
        let run = CABasicAnimation(keyPath: "bounds.size.width")
        run.fromValue = countdown.bounds.width
        run.toValue = 0
        run.duration = seconds
        run.fillMode = .forwards
        run.isRemovedOnCompletion = false
        countdown.add(run, forKey: "run")
    }
}

/// A round-ended button that answers without making the panel, or the app, active.
private final class BannerButton: NSView {
    var onClick: () -> Void = {}
    var title = "" {
        didSet {
            label.stringValue = title
            setAccessibilityLabel(title)
        }
    }
    var width: CGFloat { ceil(label.cell?.cellSize.width ?? 0) + 26 }

    private let label = NSTextField(labelWithString: "")

    init(fill: NSColor, ink: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = fill.cgColor
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = ink
        label.alignment = .center
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        label.frame = NSRect(x: 0, y: (bounds.height - 15) / 2, width: bounds.width, height: 15)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden || !frame.contains(point) ? nil : self }
    override func mouseDown(with event: NSEvent) { alphaValue = 0.7 }
    override func mouseUp(with event: NSEvent) {
        alphaValue = 1
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
}
