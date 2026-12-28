// Draws Musita's icon: `swift scripts/make-icon.swift <folder>` writes AppIcon-1024.png, a
// sheet showing it at the sizes macOS uses on a light and a dark ground, and AppIcon.iconset.
// The app's icon is built from that last one:
//
//     swift scripts/make-icon.swift build/icon
//     iconutil -c icns build/icon/AppIcon.iconset -o Resources/AppIcon.icns
//
// The mark is the app's own pill as it looks while it records: a capsule of glass holding a
// voice that trails off into dots, a sound becoming a whisper, with the light of `BarHalo`
// round each bar, amber above and blue below.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let colors = CGColorSpace(name: CGColorSpace.sRGB)!

func gradient(_ stops: [(CGFloat, NSColor)]) -> CGGradient {
    CGGradient(colorsSpace: colors, colors: stops.map { $0.1.cgColor } as CFArray, locations: stops.map { $0.0 })!
}

func bitmap(_ width: Int, _ height: Int, draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    draw(context.cgContext)
    context.flushGraphics()
    return rep
}

typealias Colour = (red: Double, green: Double, blue: Double)
/// The colours of `BarHalo.cursorOnGrey`.
let amber: Colour = (1, 0.6, 0.18), middle: Colour = (0.72, 0.85, 0.6), blue: Colour = (0.14, 0.7, 1)

func paint(_ colour: Colour, _ alpha: Double) -> NSColor {
    NSColor(srgbRed: colour.red, green: colour.green, blue: colour.blue, alpha: alpha)
}

/// A voice, and how much light its bars give.
struct Voice {
    var heights: [Double], alphas: [Double]
    var width: Double, gap: Double
    /// How far the light reaches, in widths of a bar, and how bright it is next to it. The app's
    /// reaches three, but at this size that would melt the bars into one white patch.
    var reach: Double, peak: Double
    /// How bright the ground gets from it.
    var spill: Double
    var hasPill: Bool

    static let whole = Voice(heights: [150, 108, 166, 92, 58, 34, 34], alphas: [1, 1, 1, 1, 1, 0.85, 0.6],
                             width: 34, gap: 50, reach: 2, peak: 0.85, spill: 0.12, hasPill: true)
    /// What 32 and 16 pixels can hold: fewer bars, thicker, and no pill.
    static let small = Voice(heights: [300, 480, 250, 90], alphas: [1, 1, 1, 0.8],
                             width: 84, gap: 76, reach: 1.1, peak: 0.7, spill: 0.1, hasPill: false)

    /// The bars, centred on the canvas.
    var bars: [CGRect] {
        let total = Double(heights.count) * (width + gap) - gap
        return heights.enumerated().map { index, height in
            CGRect(x: 512 - total / 2 + Double(index) * (width + gap), y: 512 - height / 2, width: width, height: height)
        }
    }
}

/// The light round all the bars, as `BarHalo` draws it round one: coloured from top to foot and
/// nearly white next to the bar. Where two meet they screen, so that they never burn out.
func light(of voice: Voice) -> CGImage {
    let side = 1024, reach = voice.reach * voice.width, radius = voice.width / 2
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    // A fixed noise under one level of grey, or the fading would show steps.
    var noise: UInt64 = 7
    for (bar, alpha) in zip(voice.bars, voice.alphas) {
        // The colours run a little past the ends, so that a dot has them all too.
        let past = 1.25 * voice.width
        let area = bar.insetBy(dx: -reach, dy: -reach).integral
        for row in Int(area.minY)..<Int(area.maxY) {
            let y = Double(row) + 0.5
            let down = min(max((bar.maxY - y + past) / (bar.height + past * 2), 0), 1)
            let (from, to, part) = down < 0.5 ? (amber, middle, down * 2) : (middle, blue, down * 2 - 1)
            let colour = [from.red + (to.red - from.red) * part, from.green + (to.green - from.green) * part,
                          from.blue + (to.blue - from.blue) * part]
            let nearest = min(max(y, bar.minY + radius), bar.maxY - radius)
            for column in Int(area.minX)..<Int(area.maxX) {
                let away = max(0, hypot(Double(column) + 0.5 - bar.midX, y - nearest) - radius) / reach
                guard away < 1 else { continue }
                let strength = pow(1 - away, 2.2) * voice.peak * alpha
                let whiteness = 0.3 * pow(1 - away, 5)
                noise = noise &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let grain = Double(noise >> 40) / Double(1 << 24)
                let at = ((side - 1 - row) * side + column) * 4
                for channel in 0..<3 {
                    let before = Double(pixels[at + channel]) / 255
                    let added = strength * (colour[channel] + (1 - colour[channel]) * whiteness)
                    pixels[at + channel] = UInt8(min(255, 255 * (before + added * (1 - before)) + grain))
                }
                pixels[at + 3] = max(pixels[at], pixels[at + 1], pixels[at + 2])
            }
        }
    }
    return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: colors,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: true,
                   intent: .defaultIntent)!
}

/// A fine line just inside a rounded shape, lit from above.
func rim(_ g: CGContext, _ rect: CGRect, radius: CGFloat, width: CGFloat, _ stops: [(CGFloat, NSColor)]) {
    g.saveGState()
    g.addPath(CGPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), cornerWidth: radius - width / 2,
                     cornerHeight: radius - width / 2, transform: nil))
    g.setLineWidth(width)
    g.replacePathWithStrokedPath()
    g.clip()
    g.drawLinearGradient(gradient(stops), start: CGPoint(x: 512, y: rect.maxY), end: CGPoint(x: 512, y: rect.minY), options: [])
    g.restoreGState()
}

/// The icon on a 1024 canvas, following the macOS grid: an 824-point body with room for its shadow.
func drawIcon(_ g: CGContext, _ voice: Voice) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Shadow under the body.
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor(white: 0, alpha: 0.38).cgColor)
    g.addPath(shape)
    g.setFillColor(NSColor.black.cgColor)
    g.fillPath()
    g.restoreGState()

    g.saveGState()
    g.addPath(shape)
    g.clip()
    // Graphite, a little lighter at the top.
    g.drawLinearGradient(gradient([(0, paint((0.17, 0.173, 0.187), 1)), (1, paint((0.05, 0.051, 0.055), 1))]),
                         start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
    // What the bars throw on it: the only colour in the icon is theirs.
    g.setBlendMode(.plusLighter)
    for (colour, y) in [(amber, 610.0), (blue, 414.0)] {
        g.saveGState()
        g.translateBy(x: 490, y: y)
        g.scaleBy(x: 1.35, y: 0.8)
        g.drawRadialGradient(gradient([(0, paint(colour, voice.spill)), (0.5, paint(colour, voice.spill * 0.38)), (1, paint(colour, 0))]),
                             startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 330, options: [])
        g.restoreGState()
    }
    g.restoreGState()
    rim(g, body, radius: 186, width: 4, [(0, NSColor(white: 1, alpha: 0.30)), (0.5, NSColor(white: 1, alpha: 0.06)),
                                         (1, NSColor(white: 1, alpha: 0.04))])

    // The pill: a film of clear glass with a bright edge.
    if voice.hasPill {
        let pill = CGRect(x: 512 - 350, y: 512 - 135, width: 700, height: 270)
        g.saveGState()
        g.addPath(CGPath(roundedRect: pill, cornerWidth: 135, cornerHeight: 135, transform: nil))
        g.clip()
        g.drawLinearGradient(gradient([(0, NSColor(white: 1, alpha: 0.13)), (1, NSColor(white: 1, alpha: 0.07))]),
                             start: CGPoint(x: 512, y: pill.maxY), end: CGPoint(x: 512, y: pill.minY), options: [])
        g.restoreGState()
        rim(g, pill, radius: 135, width: 5, [(0, NSColor(white: 1, alpha: 0.60)), (0.5, NSColor(white: 1, alpha: 0.12)),
                                             (1, NSColor(white: 1, alpha: 0.42))])
    }

    // The voice: bars that shrink to dots, left to right, and their light.
    g.saveGState()
    g.addPath(shape)
    g.clip()
    g.setBlendMode(.plusLighter)
    g.draw(light(of: voice), in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    g.restoreGState()
    for (bar, alpha) in zip(voice.bars, voice.alphas) {
        g.addPath(CGPath(roundedRect: bar, cornerWidth: bar.width / 2, cornerHeight: bar.width / 2, transform: nil))
        g.setFillColor(NSColor(white: 1, alpha: alpha).cgColor)
        g.fillPath()
    }
}

let icon = bitmap(1024, 1024) { drawIcon($0, .whole) }
try icon.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("AppIcon-1024.png"))

// The sheet: big, then the Dock and list sizes, on light and on dark.
func asImage(_ rep: NSBitmapImageRep) -> NSImage {
    let image = NSImage(size: NSSize(width: 1024, height: 1024))
    image.addRepresentation(rep)
    return image
}
let whole = asImage(icon), small = asImage(bitmap(1024, 1024) { drawIcon($0, .small) })
/// The drawing for a size in pixels.
func image(for pixels: Int) -> NSImage { pixels <= 32 ? small : whole }
let sizes: [CGFloat] = [128, 64, 32, 16]
let sheet = bitmap(1400, 720) { g in
    for (index, ground) in [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.13, alpha: 1)].enumerated() {
        let panel = CGRect(x: CGFloat(index) * 700, y: 0, width: 700, height: 720)
        g.setFillColor(ground.cgColor)
        g.fill(panel)
        g.interpolationQuality = .high
        whole.draw(in: CGRect(x: panel.minX + 40, y: 150, width: 420, height: 420))
        var y: CGFloat = 520
        for size in sizes {
            y -= size
            image(for: Int(size)).draw(in: CGRect(x: panel.minX + 500, y: y, width: size, height: size))
            y -= 36
        }
    }
}
try sheet.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("icon-sheet.png"))

// Every size an .icns holds, each drawn down from a 1024 original.
let iconset = folder.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let scaled = bitmap(pixels, pixels) { g in
            g.interpolationQuality = .high
            image(for: pixels).draw(in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        }
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try scaled.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
print("wrote", folder.path)
