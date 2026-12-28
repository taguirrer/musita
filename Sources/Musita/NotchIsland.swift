import AppKit
import DictationCore

/// The voice as a part of the notch: black like it, it grows to the sides just enough for a few
/// bars and never downwards, and goes back into it. It isn't glass, as it has to pass for the
/// camera housing. On a screen with no notch it is a tab on the top edge, no taller than the
/// menu bar. At rest there is nothing to see, but a click on the notch still starts dictating.
final class Island {
    enum Showing { case nothing, voice, voiceAndButtons, dots }

    var onClick: () -> Void = {}
    var onCancel: () -> Void = {}
    /// The pointer is on the notch, or has left it, with nothing showing.
    var onHover: (Bool) -> Void = { _ in }
    /// How loud the voice is, 30 times a second, while there are bars.
    var onLoudness: ((CGFloat) -> Void)? { didSet { wings.first?.bars.onStep = onLoudness } }
    var toolTip: String? { didSet { shape.toolTip = toolTip } }

    private let place: PillLook.Place
    // Over the menu bar.
    private let panel = NSPanel.overlay(level: NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1))
    private let shape = Shape()
    private let wings: [Wing]
    private var turn = 0

    init(_ place: PillLook.Place) {
        self.place = place
        wings = switch place {
        case .sides: [Wing(cancels: true, finishes: false), Wing(cancels: false, finishes: true)]
        default: [Wing(cancels: true, finishes: true)]
        }
        panel.contentView = NSView()
        panel.contentView?.wantsLayer = true
        panel.contentView?.addSubview(shape)
        wings.forEach(shape.addSubview)
        shape.onClick = { [weak self] in self?.onClick() }
        shape.onHover = { [weak self] in self?.onHover($0) }
        for wing in wings {
            wing.onCancel = { [weak self] in self?.onCancel() }
            wing.onDone = { [weak self] in self?.onClick() }
        }
    }

    var isShowing: Bool { panel.isVisible }

    func push(_ level: Float) { wings.forEach { $0.bars.push(level) } }
    func resetBars() { wings.forEach { $0.bars.reset() } }

    /// - Parameter root: the notch, or a point of the top edge (`PillLook.root`).
    /// - Returns: what is black once it has grown, with the notch, on screen.
    @discardableResult
    func show(_ showing: Showing, from root: NSRect, animated: Bool) -> NSRect {
        let isTab = root.width == 0
        // One of the two is enough for a tab: with no camera in the middle there are no sides.
        let shown = isTab ? Array(wings.prefix(1)) : wings
        for wing in wings { wing.show(shown.contains(wing) ? showing : .nothing, alone: isTab) }
        let width = shown[0].width

        let rest = isTab ? NSRect(x: root.midX - 13, y: root.maxY - 3, width: 26, height: 3)
            // Inside the notch's round corners.
            : NSRect(x: root.minX + 3, y: root.minY + 2, width: root.width - 6, height: root.height - 2)
        var target = rest
        if showing != .nothing {
            // To one side it reaches only the middle of the notch, so the other keeps its own corner.
            let left = isTab ? width / 2 : place == .right ? -root.width / 2 : width
            let right = isTab ? width / 2 : place == .left ? -root.width / 2 : width
            target = NSRect(x: root.minX - left, y: root.minY, width: root.width + left + right, height: root.height)
        }
        // It starts from what it was showing.
        let start = panel.isVisible ? shape.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY) : rest
        let room = start.union(target)
        panel.setFrame(room, display: false)
        let end = target.offsetBy(dx: -room.minX, dy: -room.minY)
        shape.frame = start.offsetBy(dx: -room.minX, dy: -room.minY)
        shape.reactsToHover = showing == .nothing

        let arrange = { [shape, place] in
            for (index, wing) in shown.enumerated() {
                let isLeft = place == .left || (place == .sides && index == 0) || isTab
                wing.autoresizingMask = [isLeft ? .maxXMargin : .minXMargin, .minYMargin]
                wing.frame = NSRect(x: isLeft ? 0 : shape.bounds.width - width, y: shape.bounds.height - root.height, width: width, height: root.height)
            }
        }
        arrange()
        panel.orderFrontRegardless()

        turn += 1
        let turn = turn
        let finish = { [weak self] in
            guard let self, self.turn == turn else { return }
            // No bigger than what is seen, so it never takes a click meant for the menu bar.
            self.shape.frame = NSRect(origin: .zero, size: target.size)
            self.panel.setFrame(target, display: true)
        }
        let black = isTab ? target : target.union(root)
        guard animated, start != target else {
            shape.frame = end
            arrange()
            finish()
            return black
        }
        wings.forEach { $0.alphaValue = 0 }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            context.allowsImplicitAnimation = true
            shape.animator().frame = end
            wings.forEach { $0.animator().alphaValue = 1 }
        } completionHandler: { finish() }
        return black
    }

    func hide() {
        turn += 1
        wings.forEach { $0.show(.nothing, alone: false) }
        panel.orderOut(nil)
    }

    /// The black: square at the top, where the screen ends, and round at the bottom.
    private final class Shape: NSView {
        var onClick: () -> Void = {}
        var onHover: (Bool) -> Void = { _ in }
        var reactsToHover = false

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = .black
            layer?.cornerRadius = 10
            layer?.cornerCurve = .continuous
            layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            layer?.masksToBounds = true
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            layer?.cornerRadius = min(10, bounds.height / 2)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { onClick() }
        override func mouseEntered(with event: NSEvent) { if reactsToHover { onHover(true) } }
        override func mouseExited(with event: NSEvent) { if reactsToHover { onHover(false) } }
    }

    /// What is seen beside the camera: a few bars or the dots, between the buttons it has.
    private final class Wing: NSView {
        let bars = LevelBars()
        var onCancel: () -> Void = {}
        var onDone: () -> Void = {}
        private let dots = BusyDots()
        private let cancel = PillButton(.cancel, symbolSize: 6.5), done = PillButton(.done, symbolSize: 6.5)
        private let cancels: Bool, finishes: Bool
        private static let button: CGFloat = 14, voice: CGFloat = 19, edge: CGFloat = 7, gap: CGFloat = 5

        /// As narrow as what it shows allows.
        var width: CGFloat {
            let buttons = [cancel, done].filter { !$0.isHidden }.count
            return Self.edge * 2 + Self.voice + CGFloat(buttons) * (Self.button + Self.gap)
        }

        init(cancels: Bool, finishes: Bool) {
            (self.cancels, self.finishes) = (cancels, finishes)
            super.init(frame: .zero)
            for view in [bars, dots, cancel, done] as [NSView] {
                view.isHidden = true
                addSubview(view)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        /// - Parameter alone: it is all there is, so it has both buttons.
        func show(_ showing: Showing, alone: Bool) {
            bars.isAnimating = showing == .voice || showing == .voiceAndButtons
            dots.isAnimating = showing == .dots
            cancel.isHidden = showing != .voiceAndButtons || !(cancels || alone)
            done.isHidden = showing != .voiceAndButtons || !(finishes || alone)
        }

        override func resizeSubviews(withOldSize oldSize: NSSize) { arrange() }

        private func arrange() {
            let size = Self.button, y = ((bounds.height - size) / 2).rounded()
            cancel.frame = NSRect(x: Self.edge, y: y, width: size, height: size)
            done.frame = NSRect(x: bounds.width - Self.edge - size, y: y, width: size, height: size)
            let x = cancel.isHidden ? Self.edge : cancel.frame.maxX + Self.gap
            bars.frame = NSRect(x: x, y: ((bounds.height - 14) / 2).rounded(), width: Self.voice, height: 14)
            dots.frame = NSRect(x: x, y: 0, width: Self.voice, height: bounds.height)
        }

        /// The buttons are too small to aim at, so each answers for its end; the rest finishes
        /// or goes hands-free, as a click on the notch does.
        override func hitTest(_ point: NSPoint) -> NSView? {
            frame.contains(point) && !(cancel.isHidden && done.isHidden) ? self : nil
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            let x = convert(event.locationInWindow, from: nil).x
            if !cancel.isHidden, x < cancel.frame.maxX + Self.gap { onCancel() } else { onDone() }
        }
    }
}
