import AppKit
import DictationCore
import SwiftUI

/// How the pill looks and where it goes: `standard`, unless `--look` on the command line asks
/// for something else, with words joined by "+". Only `standard` is for people to use; the rest
/// are looks that were tried on the way to it. Without any of these words it is the pill there
/// was before, 16 points of smoked glass, which `classic` asks for:
///
/// - `glow`: orange and pink light behind the pill, stronger with the voice.
/// - `glass`: the system's clear glass under the shade of the iPhone's search bar: black at the
///   top, letting through at the foot what is behind, blurred.
/// - `lens`: the same, but bent by the edge and sharp, as on the iPhone (see `GlassLens`).
/// - `dock`: the same sharp glass, but under one even grey film from top to foot, as light as the
///   Dock's and the home screen's search button on the iPhone, with buttons that fill the ends.
/// - `big`, `mid`: 34 or 24 points tall instead of 16, so that the edge of the glass has room to show.
/// - `halo`: a light close round each bar, amber at the top and blue at the foot, as the text
///   cursor of the iPhone's search; `halo-icon`, in the orange and pink of the app's icon.
/// - `dot`: a round button at the foot, just big enough for a few bars; it widens only for words
///   or, hands-free, under the pointer, for its cancel and done.
/// - `float`: a round button anywhere on the screen: it is dragged, stays where it is left on each
///   screen, and a click starts and stops dictating.
/// - `left`, `right`, `sides`: (set aside, see `Island`) while dictating, the notch grows to that side, or to both, with
///   the voice; on a screen without one, a tab as small hangs from its top edge. Whatever has
///   words to read stays in the pill at the foot, which otherwise isn't there.
/// - `no-notch`, `reduce-motion`, `reduce-transparency`: as if this Mac were so. The tab goes a
///   little to the left, or the real notch would hide it.
struct PillLook {
    enum Place { case bottom, dot, float, left, right, sides }

    var place = Place.bottom
    var glows = false
    private var isClear = false
    private var isSharp = false
    private var isEven = false
    /// How tall one line is, if not the usual.
    private(set) var tall: CGFloat?
    private var light: BarHalo?
    var halo: BarHalo? { isEven && lightIsCursor ? .cursorOnGrey : light }
    private var lightIsCursor = false
    var isBig: Bool { tall == 34 }
    var isMid: Bool { tall == 24 }
    var ignoresNotch = false
    private var forcesReduceMotion = false
    private var forcesReduceTransparency = false

    init(_ words: String = "") {
        for word in words.split(separator: "+") {
            switch word {
            case "glow": glows = true
            case "glass": isClear = true
            case "lens": (isClear, isSharp) = (true, true)
            case "dock": (isClear, isSharp, isEven) = (true, true, true)
            case "big": tall = 34
            case "mid": tall = 24
            case "halo": (light, lightIsCursor) = (.cursor, true)
            case "halo-icon": (light, lightIsCursor) = (.icon, false)
            case "dot": place = .dot
            case "float": place = .float
            case "left": place = .left
            case "right": place = .right
            case "sides": place = .sides
            case "no-notch": ignoresNotch = true
            case "reduce-motion": forcesReduceMotion = true
            case "reduce-transparency": forcesReduceTransparency = true
            case "classic": break
            default: FileHandle.standardError.write(Data("--look: unknown word \(word)\n".utf8))
            }
        }
    }

    static let standard = PillLook("dock+mid+halo")

    /// The one asked for on the command line, or the standard one.
    static let asked: PillLook = {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--look"), arguments.count > flag + 1 else { return .standard }
        return PillLook(arguments[flag + 1])
    }()

    var reducesMotion: Bool { forcesReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var reducesTransparency: Bool { forcesReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    /// A light one sees through is just what Reduce Transparency asks not to have.
    var showsGlow: Bool { glows && !reducesTransparency }
    var showsClearGlass: Bool { isClear && !reducesTransparency }
    var showsLens: Bool { isSharp && !reducesTransparency }
    /// What goes between the clear glass and the bars; nil over smoked glass, which needs none.
    var shade: GlassShade? { showsClearGlass ? GlassShade(isEven: isEven) : nil }
    /// How much of the system's blur stays. The iPhone's search button leaves a
    /// little: past 1 the bend of a line under the edge can't be seen any more, and at 0 the
    /// letters behind stay readable. Behind words it is more, or both would run together.
    func blur(behindWords: Bool) -> CGFloat { isEven ? (behindWords ? 2.5 : 0.6) : 0.4 }
    /// Makes up for the colour the film takes away.
    var saturation: CGFloat { isEven ? 1.4 : 1 }
    /// How wide the cancel and done buttons are. In the even glass their circle and the pill's
    /// end share a centre, 4 points apart, as the system nests its round shapes.
    var button: CGFloat { isEven && isMid ? 16 : 11 }

    var usesNotch: Bool { [.left, .right, .sides].contains(place) }
    /// Whether something stays on screen between dictations, to be clicked: the floating button,
    /// or the notch. The pill at the foot doesn't.
    var restsOnScreen: Bool { place == .float || usesNotch }
    /// How big the button is when it is round.
    var diameter: CGFloat? { place == .dot ? (isBig ? 34 : 20) : place == .float ? (isBig ? 34 : 26) : nil }
    /// How tall anything of one line is, at least.
    var lineHeight: CGFloat? { diameter ?? tall }

    /// What the island grows out of: the notch, or a point of the top edge, as tall as a menu bar.
    func root(on screen: NSScreen) -> NSRect {
        if !ignoresNotch, let notch = screen.notch { return notch }
        let height: CGFloat = 24
        return NSRect(x: screen.frame.midX - (ignoresNotch ? 200 : 0), y: screen.frame.maxY - height, width: 0, height: height)
    }
}

extension NSScreen {
    /// Where the camera housing is, if this screen has one.
    var notch: NSRect? {
        guard safeAreaInsets.top > 0, let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return nil }
        return NSRect(x: frame.minX + left.width, y: frame.maxY - safeAreaInsets.top,
                      width: frame.width - left.width - right.width, height: safeAreaInsets.top)
    }
}

extension NSPanel {
    /// A see-through panel that is on every space and never takes focus.
    static func overlay(level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = level
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        return panel
    }
}

/// The light behind the pill: the app icon's orange to the left and pink to the right, fading
/// out all round. It is one small picture, drawn once and stretched; following the voice only
/// changes how opaque it is. Clicks go through it.
final class PillGlow {
    /// How strong the light is, by what the pill is doing. It lies over whatever is on screen,
    /// so it stays well under the website's 0.85, where the text next to it couldn't be read:
    /// at `loud`, black on white keeps a contrast of 5 to 1 at the worst spot, and white on black almost 4.
    static let off: Float = 0, rest: Float = 0.16, working: Float = 0.32, listening: Float = 0.4
    private static let quiet: Float = 0.24, loud: Float = 0.48

    // Under the pill, its words and the menu bar's icons.
    private let panel = NSPanel.overlay(level: NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1))
    private let light = CALayer()
    private var voice: Float = 0

    init() {
        panel.ignoresMouseEvents = true
        let view = NSView()
        view.wantsLayer = true
        panel.contentView = view
        light.opacity = 0
        view.layer?.addSublayer(light)
        light.contents = Self.picture
    }

    private static let picture: CGImage? = {
        let size = CGSize(width: 256, height: 128), space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // The colour, where its middle is and how far it reaches, in parts of the width.
        let lights: [(red: CGFloat, green: CGFloat, blue: CGFloat, x: CGFloat, reach: CGFloat)] = [(1, 0.52, 0.2, 0.38, 0.38), (0.95, 0.25, 0.54, 0.64, 0.36)]
        for light in lights {
            // Eased, so that it has no edge to see, which is what the website's blur does.
            let colours = [1, 0.8, 0.45, 0.14, 0].map { CGColor(colorSpace: space, components: [light.red, light.green, light.blue, $0])! }
            guard let gradient = CGGradient(colorsSpace: space, colors: colours as CFArray, locations: [0, 0.25, 0.5, 0.75, 1]) else { continue }
            context.saveGState()
            context.translateBy(x: size.width * light.x, y: size.height / 2)
            context.scaleBy(x: size.width * light.reach, y: size.height / 2)
            context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            context.restoreGState()
        }
        return context.makeImage()
    }()

    /// Lights up around `pill`, reaching the same distance past any size of it; round, if it is.
    func show(around pill: NSRect, strength: Float, animated: Bool) {
        voice = 0
        let frame = pill.insetBy(dx: pill.width > pill.height ? -84 : -50, dy: -44)
        if panel.frame != frame {
            // Somewhere else it comes up from nothing, rather than arriving lit.
            if !panel.frame.intersects(frame) { set(0, seconds: 0) }
            panel.setFrame(frame, display: true)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            light.frame = NSRect(origin: .zero, size: frame.size)
            CATransaction.commit()
        }
        set(strength, seconds: animated ? 0.35 : 0)
        panel.orderFrontRegardless()
    }

    /// Goes along with the pill as it is dragged.
    func move(to pill: NSRect) {
        panel.setFrameOrigin(NSPoint(x: pill.midX - panel.frame.width / 2, y: pill.midY - panel.frame.height / 2))
    }

    /// Follows the voice, `loudness` going from 0 to 1, slower than the bars do: a light that
    /// flickers with each syllable would be a distraction. It is set at the bars' own 30 frames
    /// a second: animated, it kept the screen redrawing at 120 and took three times the work.
    func follow(_ loudness: CGFloat) {
        let target = Float(loudness)
        voice += (target - voice) * (target > voice ? 0.22 : 0.06)
        set(Self.quiet + (Self.loud - Self.quiet) * voice, seconds: 0)
    }

    func hide() { panel.orderOut(nil) }

    private func set(_ strength: Float, seconds: Double) {
        guard abs(light.opacity - strength) > 0.004 else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(seconds)
        CATransaction.setDisableActions(seconds == 0)
        light.opacity = strength
        CATransaction.commit()
    }
}

/// What lies over clear glass. Even, a film of one grey, as the system's own glass has. Otherwise
/// black: solid where the bars and the words are, and thinning out towards
/// the foot, where the edge bends what is behind. Measured on the iPhone's search bar: black down
/// to the middle, and at the very edge a third.
final class GlassShade: CAGradientLayer {
    /// The light along the top and the foot of the edge. In Apple's design kit for macOS 27 the
    /// small glass has two such lines, 40 % brighter than what is under them, and none at the ends.
    private let rim = CAGradientLayer()
    private let rimLine = CAShapeLayer()

    /// One grey from top to foot, instead of black at the top.
    private let isEven: Bool

    /// White on it has a contrast of 4.5 to 1 over a white page, enough for small words; over a
    /// dark page it lifts the pill off it, as the system's glass does.
    private static let film = NSColor(white: 0.12, alpha: 0.5).cgColor

    init(isEven: Bool) {
        self.isEven = isEven
        super.init()
        rim.startPoint = CGPoint(x: 0.5, y: 0)
        rim.endPoint = CGPoint(x: 0.5, y: 1)
        rim.colors = (isEven ? [0.55, 0.1, 0.1, 0.45] : [0.5, 0.06, 0.06, 0.4]).map { NSColor(white: 1, alpha: $0).cgColor }
        rim.locations = [0, 0.3, 0.7, 1]
        rimLine.fillColor = nil
        rimLine.strokeColor = NSColor.white.cgColor
        rimLine.lineWidth = Self.line(isEven)
        rim.mask = rimLine
        addSublayer(rim)
        // From the foot up, as layers count on a Mac.
        startPoint = CGPoint(x: 0.5, y: 0)
        endPoint = CGPoint(x: 0.5, y: 1)
    }
    override init(layer: Any) {
        isEven = (layer as? GlassShade)?.isEven ?? false
        super.init(layer: layer)
    }

    private static func line(_ isEven: Bool) -> CGFloat { isEven ? 0.5 : 0.75 }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// - Parameter forBars: with only bars to see, the foot under them is almost bare glass.
    func fill(_ bounds: CGRect, radius: CGFloat, forBars: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = bounds
        cornerRadius = radius
        rim.frame = CGRect(origin: .zero, size: bounds.size)
        rimLine.frame = rim.bounds
        let inset = rimLine.lineWidth / 2, line = rim.bounds.insetBy(dx: inset, dy: inset), curve = min(radius - inset, line.height / 2)
        rimLine.path = CGPath(roundedRect: line, cornerWidth: curve, cornerHeight: curve, transform: nil)
        if isEven {
            cornerCurve = curve < line.height / 2 ? .continuous : .circular
            if cornerCurve == .continuous { rimLine.path = Path(roundedRect: line, cornerRadius: curve, style: .continuous).cgPath }
            (colors, backgroundColor) = (nil, Self.film)
            CATransaction.commit()
            return
        }
        let blacks: [CGFloat] = forBars ? [0.05, 0.45, 0.8, 1] : [0.3, 0.55, 0.88, 1]
        colors = blacks.map { NSColor(white: 0, alpha: $0).cgColor }
        switch bounds.height {
        case _ where forBars: locations = [0.02, 0.27, 0.5, 0.8]
        case ...26: locations = [0, 0.22, 0.5, 0.75]
        // With height to spare, more of the foot is left for the glass.
        case ...40: locations = [0.08, 0.32, 0.5, 0.72]
        // Over several lines, only the edge: the last one has to be read too.
        default: locations = [0, 3, 6, 9].map { NSNumber(value: $0 / Double(bounds.height)) }
        }
        CATransaction.commit()
    }
}

/// The light close round a bar, measured on the text cursor of the iPhone's search: next to the
/// stroke almost half as bright as it and nearly white, and coloured as it fades, over about
/// three times its width. A picture for each height, a quarter of a point apart: stretching one
/// would square off the light round the short bars.
struct BarHalo {
    /// How far it reaches past the bar.
    static let reach: CGFloat = 5
    private static let width = 1.6, step = 0.25, tallest = 11.0
    private let pictures: [CGImage?]

    /// Amber, through green, to blue.
    static let cursor = BarHalo(top: (1, 0.66, 0.3), middle: (0.72, 0.85, 0.66), foot: (0.25, 0.75, 1))
    /// Stronger, for a grey ground, which takes the colour out of the other.
    static let cursorOnGrey = BarHalo(top: (1, 0.6, 0.18), middle: (0.72, 0.85, 0.6), foot: (0.14, 0.7, 1), peak: 0.95)
    static let icon = BarHalo(top: (1, 0.52, 0.2), middle: (1, 0.4, 0.38), foot: (0.95, 0.25, 0.54))

    private typealias Colour = (Double, Double, Double)

    private init(top: Colour, middle: Colour, foot: Colour, peak: Double = 0.7) {
        pictures = stride(from: Self.width, through: Self.tallest + Self.step, by: Self.step).map {
            Self.picture(height: $0, top: top, middle: middle, foot: foot, peak: peak)
        }
    }

    private static func picture(height tall: Double, top: Colour, middle: Colour, foot: Colour, peak: Double) -> CGImage? {
        // Four pixels a point.
        let scale = 4.0, bar = (width: Self.width, height: tall), reach = Double(Self.reach)
        let width = Int((bar.width + reach * 2) * scale), height = Int((bar.height + reach * 2) * scale)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            let y = (Double(row) + 0.5) / scale - reach
            // The colours run a little past the ends, so that a dot has them all too.
            let down = min(max((y + 2) / (bar.height + 4), 0), 1)
            let (from, to, part) = down < 0.5 ? (top, middle, down * 2) : (middle, foot, down * 2 - 1)
            let colour = [from.0 + (to.0 - from.0) * part, from.1 + (to.1 - from.1) * part, from.2 + (to.2 - from.2) * part]
            for column in 0..<width {
                let x = (Double(column) + 0.5) / scale - reach - bar.width / 2
                let radius = bar.width / 2
                let nearest = min(max(y, radius), bar.height - radius)
                let away = max(0, hypot(x, y - nearest) - radius) / (reach - 0.2)
                let light = away >= 1 ? 0 : pow(1 - away, 2.2) * peak
                let whiteness = 0.45 * pow(1 - min(away, 1), 4)
                let at = (row * width + column) * 4
                for channel in 0..<3 { pixels[at + channel] = UInt8(255 * light * (colour[channel] + (1 - colour[channel]) * whiteness)) }
                pixels[at + 3] = UInt8(255 * light)
            }
        }
        return CGDataProvider(data: Data(pixels) as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    func draw(around bar: NSRect, strength: CGFloat) {
        let index = min(max(Int(((Double(bar.height) - Self.width) / Self.step).rounded()), 0), pictures.count - 1)
        guard let picture = pictures[index], let context = NSGraphicsContext.current?.cgContext else { return }
        let size = CGSize(width: Double(picture.width) / 4, height: Double(picture.height) / 4)
        context.saveGState()
        // Where two of them meet, they add up.
        context.setBlendMode(.plusLighter)
        context.setAlpha(strength)
        context.draw(picture, in: CGRect(x: bar.midX - size.width / 2, y: bar.midY - size.height / 2, width: size.width, height: size.height))
        context.restoreGState()
    }
}

/// Takes the blur out of the system's glass and lets its edge bend more, like the knobs in
/// Apple's design kits (frost 0, refraction 0.8), which macOS has no
/// public way to ask for: `NSGlassEffectView` blurs in both of its styles. It reaches into the
/// layers AppKit makes, so a macOS update may undo it: every name is looked up before it is
/// used, and where anything isn't as expected the glass stays as the system draws it, blurred.
enum GlassLens {
    /// - Parameter blur: what is left of it, in the filter's own measure, which goes up to the system's 5.
    static func sharpen(_ glass: NSView, blur: CGFloat, saturation: CGFloat) {
        guard let layer = glass.layer, let backdrop = backdrop(in: layer) else { return }
        let height = min(glass.bounds.height, 34)
        let wanted: [(String, CGFloat)] = [
            ("inputBlurRadius", blur),
            ("inputInnerRefractionHeight", (height * 0.4).rounded()),
            ("inputInnerRefractionAmount", -(height * 0.9).rounded()),
            ("inputFaceColorMatrixSaturation", saturation),
        ]
        for case let filter as NSObject in backdrop.filters ?? [] {
            guard filter.responds(to: NSSelectorFromString("inputKeys")), filter.responds(to: NSSelectorFromString("name")),
                  let keys = filter.value(forKey: "inputKeys") as? [String],
                  let name = filter.value(forKey: "name") as? String, name == "glassBackground" else { continue }
            for (key, value) in wanted where keys.contains(key) {
                let path = "filters.\(name).\(key)"
                // AppKit puts its own back whenever the glass changes size.
                if (backdrop.value(forKeyPath: path) as? NSNumber)?.doubleValue != Double(value) {
                    backdrop.setValue(value, forKeyPath: path)
                }
            }
        }
    }

    private static func backdrop(in layer: CALayer) -> CALayer? {
        if NSStringFromClass(type(of: layer)) == "CABackdropLayer" { return layer }
        for child in layer.sublayers ?? [] {
            if let found = backdrop(in: child) { return found }
        }
        return nil
    }
}

/// Where the floating button was left on each screen. In a file of its own while it is an
/// experiment, so trying it out changes nothing in the app's settings.
enum PillSpots {
    private static let defaults = UserDefaults(suiteName: "musita.pill-spots")

    private static func key(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let id = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, id) as String
    }

    /// The button's centre. Until it is moved, halfway up the right edge: margins and scroll
    /// bars, where hardly anything is written, and away from the send button of a chat.
    static func spot(on screen: NSScreen) -> NSPoint {
        guard let saved = key(screen).flatMap({ defaults?.array(forKey: $0) }) as? [Double], saved.count == 2 else {
            return NSPoint(x: screen.visibleFrame.maxX - 32, y: screen.visibleFrame.midY)
        }
        return NSPoint(x: screen.frame.minX + saved[0], y: screen.frame.minY + saved[1])
    }

    static func leave(at spot: NSPoint, on screen: NSScreen) {
        guard let key = key(screen) else { return }
        defaults?.set([spot.x - screen.frame.minX, spot.y - screen.frame.minY], forKey: key)
    }
}

/// Where the text cursor is, so that a floating button can get out of its way.
enum Caret {
    /// Asks the app in front, off the main thread; `answer` isn't called if it doesn't say.
    static func find(_ answer: @escaping (NSRect) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let field = FocusedElement.current(timeout: 0.3) else { return }
            var value: CFTypeRef?, range = CFRange()
            guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range) else { return }
            // The letter after the cursor, or the one before at the end of the text: asked about
            // the cursor itself, macOS's own text views answer with the line above.
            let letters = [CFRange(location: range.location, length: 1), CFRange(location: range.location - 1, length: 1), range]
            guard let rect = letters.lazy.compactMap({ bounds(of: $0, in: field) }).first else { return }
            DispatchQueue.main.async {
                // Accessibility counts down from the top of the first screen.
                guard let top = NSScreen.screens.first?.frame.maxY else { return }
                answer(NSRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height))
            }
        }
    }

    private static func bounds(of range: CFRange, in field: AXUIElement) -> CGRect? {
        var range = range, bounds: CFTypeRef?, rect = CGRect.zero
        guard range.location >= 0, let asked = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString, asked, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID(),
              AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
        return rect
    }
}
