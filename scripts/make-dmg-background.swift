// Draws the picture behind the icons of the installer's window: scripts/make-dmg.sh --layout.
// Light whatever the Mac's appearance: the Finder writes the names in black over a picture.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let size = NSSize(width: 660, height: 420)

func line(_ text: String, _ font: NSFont, _ color: NSColor, top: CGFloat) {
    let drawn = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    drawn.draw(at: NSPoint(x: (size.width - drawn.size().width) / 2, y: size.height - top - drawn.size().height))
}

for scale in [1, 2] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGradient(starting: NSColor(white: 0.985, alpha: 1), ending: NSColor(white: 0.915, alpha: 1))!
        .draw(in: NSRect(origin: .zero, size: size), angle: -90)
    line("Drag Musita to Applications", .systemFont(ofSize: 20, weight: .semibold), NSColor(white: 0.12, alpha: 1), top: 38)
    line("Arrastra Musita a Aplicaciones", .systemFont(ofSize: 14), NSColor(white: 0.42, alpha: 1), top: 68)
    // The app's mark, turned into the way across: a voice that trails off into dots, and a tip.
    NSColor(white: 0.45, alpha: 1).setFill()
    let middle = size.height - 200
    for (index, height) in [10, 22, 34, 20, 28, 14, 8, 5, 5, 5].enumerated() {
        let bar = NSRect(x: 278 + CGFloat(index) * 9, y: middle - CGFloat(height) / 2, width: 5, height: CGFloat(height))
        NSBezierPath(roundedRect: bar, xRadius: 2.5, yRadius: 2.5).fill()
    }
    let tip = NSBezierPath()
    tip.move(to: NSPoint(x: 371, y: middle + 9))
    tip.line(to: NSPoint(x: 381, y: middle))
    tip.line(to: NSPoint(x: 371, y: middle - 9))
    tip.lineWidth = 5
    tip.lineCapStyle = .round
    tip.lineJoinStyle = .round
    NSColor(white: 0.45, alpha: 1).setStroke()
    tip.stroke()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try! rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
}
