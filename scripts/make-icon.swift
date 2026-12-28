// Draws Musita's icon: `swift scripts/make-icon.swift <folder>` writes AppIcon-1024.png, a
// sheet showing it at the sizes macOS uses on a light and a dark ground, and AppIcon.iconset.
// The app's icon is built from that last one:
//
//     swift scripts/make-icon.swift build/icon
//     iconutil -c icns build/icon/AppIcon.iconset -o Resources/AppIcon.icns
//
// The mark is the app's own pill: a capsule of smoked glass holding a voice that trails off
// into dots, a sound becoming a whisper.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let colors = CGColorSpaceCreateDeviceRGB()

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

/// The icon on a 1024 canvas, following the macOS grid: an 824-point body with room for its shadow.
func drawIcon(_ g: CGContext) {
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
    g.drawLinearGradient(gradient([(0, NSColor(red: 0.17, green: 0.175, blue: 0.20, alpha: 1)),
                                   (1, NSColor(red: 0.045, green: 0.047, blue: 0.058, alpha: 1))]),
                         start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
    // Warmth behind the glass, for it to pick up: the only colour in the icon.
    g.drawRadialGradient(gradient([(0, NSColor(red: 1.0, green: 0.52, blue: 0.20, alpha: 0.55)),
                                   (1, NSColor(red: 1.0, green: 0.52, blue: 0.20, alpha: 0))]),
                         startCenter: CGPoint(x: 400, y: 470), startRadius: 0,
                         endCenter: CGPoint(x: 400, y: 470), endRadius: 330, options: [])
    g.drawRadialGradient(gradient([(0, NSColor(red: 0.95, green: 0.25, blue: 0.55, alpha: 0.40)),
                                   (1, NSColor(red: 0.95, green: 0.25, blue: 0.55, alpha: 0))]),
                         startCenter: CGPoint(x: 650, y: 560), startRadius: 0,
                         endCenter: CGPoint(x: 650, y: 560), endRadius: 300, options: [])
    g.restoreGState()

    // Rim of the body: lit from above.
    g.saveGState()
    g.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
    g.setLineWidth(4)
    g.replacePathWithStrokedPath()
    g.clip()
    g.drawLinearGradient(gradient([(0, NSColor(white: 1, alpha: 0.30)), (0.5, NSColor(white: 1, alpha: 0.06)),
                                   (1, NSColor(white: 1, alpha: 0.02))]),
                         start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
    g.restoreGState()

    // The pill: smoked glass over the warmth.
    let pill = CGRect(x: 512 - 330, y: 512 - 118, width: 660, height: 236)
    let capsule = CGPath(roundedRect: pill, cornerWidth: 118, cornerHeight: 118, transform: nil)
    g.saveGState()
    g.addPath(capsule)
    g.clip()
    g.setFillColor(NSColor(white: 0.02, alpha: 0.46).cgColor)
    g.fill(pill)
    g.drawLinearGradient(gradient([(0, NSColor(white: 1, alpha: 0.16)), (0.55, NSColor(white: 1, alpha: 0.02)),
                                   (1, NSColor(white: 1, alpha: 0.05))]),
                         start: CGPoint(x: 512, y: pill.maxY), end: CGPoint(x: 512, y: pill.minY), options: [])
    g.restoreGState()
    g.saveGState()
    g.addPath(CGPath(roundedRect: pill.insetBy(dx: 3, dy: 3), cornerWidth: 115, cornerHeight: 115, transform: nil))
    g.setLineWidth(6)
    g.replacePathWithStrokedPath()
    g.clip()
    g.drawLinearGradient(gradient([(0, NSColor(white: 1, alpha: 0.62)), (0.6, NSColor(white: 1, alpha: 0.16)),
                                   (1, NSColor(white: 1, alpha: 0.30))]),
                         start: CGPoint(x: 512, y: pill.maxY), end: CGPoint(x: 512, y: pill.minY), options: [])
    g.restoreGState()

    // The voice: bars that shrink to dots, left to right.
    let width: CGFloat = 46, gap: CGFloat = 36
    let heights: [CGFloat] = [148, 112, 148, 92, 60, 46, 46]
    let alphas: [CGFloat] = [1, 1, 1, 1, 0.92, 0.72, 0.5]
    let total = CGFloat(heights.count) * width + CGFloat(heights.count - 1) * gap
    var x = 512 - total / 2
    for (height, alpha) in zip(heights, alphas) {
        let bar = CGRect(x: x, y: 512 - height / 2, width: width, height: height)
        g.addPath(CGPath(roundedRect: bar, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
        g.setFillColor(NSColor(white: 1, alpha: alpha).cgColor)
        g.fillPath()
        x += width + gap
    }
}

let icon = bitmap(1024, 1024, draw: drawIcon)
try icon.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("AppIcon-1024.png"))

// The sheet: big, then the Dock and list sizes, on light and on dark.
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.addRepresentation(icon)
let sizes: [CGFloat] = [128, 64, 32, 16]
let sheet = bitmap(1400, 720) { g in
    for (index, ground) in [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.13, alpha: 1)].enumerated() {
        let panel = CGRect(x: CGFloat(index) * 700, y: 0, width: 700, height: 720)
        g.setFillColor(ground.cgColor)
        g.fill(panel)
        g.interpolationQuality = .high
        image.draw(in: CGRect(x: panel.minX + 40, y: 150, width: 420, height: 420))
        var y: CGFloat = 520
        for size in sizes {
            y -= size
            image.draw(in: CGRect(x: panel.minX + 500, y: y, width: size, height: size))
            y -= 36
        }
    }
}
try sheet.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("icon-sheet.png"))

// Every size an .icns holds, each drawn down from the 1024 original.
let iconset = folder.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let scaled = bitmap(pixels, pixels) { g in
            g.interpolationQuality = .high
            image.draw(in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        }
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try scaled.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
print("wrote", folder.path)
