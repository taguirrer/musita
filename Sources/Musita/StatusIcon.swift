import AppKit
import DictationCore

/// The menu bar icon: the app's pill, drawn small. A capsule outline holding a voice that
/// trails off into dots, as on the app icon; filled in while listening, only dots while the
/// model loads, an exclamation mark when it failed. Template images, so the menu bar colours
/// them for light, dark and tinted bars.
enum StatusIcon {
    enum State {
        case ready, listening, loading, failed, off
        /// Recording a meeting: the pill in red, the one icon in colour.
        case meeting
    }

    /// As wide as the battery, and no taller.
    private static let size = NSSize(width: 25, height: 13)
    private static let bar: CGFloat = 1.5, gap: CGFloat = 1.5

    /// - Parameter badge: a dot on the top right corner: a new version is on its way.
    static func image(_ state: State, badge: Bool = false) -> NSImage {
        if state == .meeting { return recording() }
        guard badge else { return image(state) }
        let plain = image(state)
        let image = NSImage(size: size, flipped: false) { bounds in
            plain.draw(in: bounds)
            let centre = NSPoint(x: bounds.maxX - 2.5, y: bounds.maxY - 2.5)
            // A clear ring around the dot keeps it apart from the capsule's outline.
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: NSRect(x: centre.x - 4, y: centre.y - 4, width: 8, height: 8)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: centre.x - 2.5, y: centre.y - 2.5, width: 5, height: 5)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = tr("Musita · versión nueva en camino", "Musita · new version on its way")
        return image
    }

    private static func image(_ state: State) -> NSImage {
        let image = NSImage(size: size, flipped: false) { bounds in
            let capsule = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.625, dy: 0.625),
                                       xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            NSColor.black.setFill()
            NSColor.black.setStroke()
            switch state {
            case .ready:
                capsule.lineWidth = 1.25
                capsule.stroke()
                marks([7.5, 4.5, 7.5, 4, bar, bar], fading: true, in: bounds)
            case .listening:
                // Solid, with the voice cut out of it: unmistakably on, without colour.
                capsule.fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                marks([5, 8, 6, 8.5, 4.5, 7], fading: false, in: bounds)
            case .loading:
                capsule.lineWidth = 1.25
                capsule.stroke()
                marks([bar, bar, bar], fading: false, in: bounds, gap: 2.5)
            case .off:
                // Faint, and struck through: there, but not listening.
                NSColor.black.withAlphaComponent(0.45).setStroke()
                capsule.lineWidth = 1.25
                capsule.stroke()
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: bounds.minX + 6, y: bounds.minY + 1))
                slash.line(to: NSPoint(x: bounds.maxX - 6, y: bounds.maxY - 1))
                slash.lineWidth = 1.5
                slash.lineCapStyle = .round
                NSColor.black.setStroke()
                slash.stroke()
            case .meeting:
                break
            case .failed:
                capsule.lineWidth = 1.25
                capsule.stroke()
                let x = bounds.midX - bar / 2
                NSBezierPath(roundedRect: NSRect(x: x, y: bounds.midY - 1.25, width: bar, height: 5),
                             xRadius: bar / 2, yRadius: bar / 2).fill()
                NSBezierPath(ovalIn: NSRect(x: x, y: bounds.midY - 3.75, width: bar, height: bar)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Musita"
        return image
    }

    /// The same pill, filled red around a dot: recording, the one icon in colour. As wide as the
    /// others, so nothing in the menu bar moves when a meeting starts.
    private static func recording() -> NSImage {
        let image = NSImage(size: size, flipped: false) { bounds in
            let capsule = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                       xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            NSColor.systemRed.setFill()
            capsule.fill()
            let dot: CGFloat = 5
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - dot / 2, y: bounds.midY - dot / 2, width: dot, height: dot)).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = tr("Musita graba una reunión", "Musita is recording a meeting")
        return image
    }

    /// A row of rounded bars of the given heights, centred; a height of one bar's width is a dot.
    private static func marks(_ heights: [CGFloat], fading: Bool, in bounds: NSRect, gap: CGFloat = gap) {
        let total = CGFloat(heights.count) * bar + CGFloat(heights.count - 1) * gap
        var x = bounds.midX - total / 2
        for (index, height) in heights.enumerated() {
            // The last two of a fading voice are fainter, as it dies away.
            let alpha: CGFloat = fading && index >= heights.count - 2 ? (index == heights.count - 1 ? 0.5 : 0.75) : 1
            NSColor.black.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: bounds.midY - height / 2, width: bar, height: height),
                         xRadius: bar / 2, yRadius: bar / 2).fill()
            x += bar + gap
        }
    }
}
