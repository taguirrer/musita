// Draws the pictures that a link to the site shows when it is shared:
//
//     swift scripts/make-share.swift site/img
//
// writes share-en.png and share-es.png there, with the icon.png it finds in the same folder. The
// words, the weights and the light are those of the top of the page: see `.voice` and
// `.sheet::after` in site/style.css.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "site/img")
let width = 1200, height = 630

typealias Colour = (red: Double, green: Double, blue: Double)
/// The site's dark ground, and the ends of `BarHalo.cursorOnGrey`.
let ground: Colour = (0.125, 0.133, 0.169), amber: Colour = (1, 0.6, 0.18), blue: Colour = (0.14, 0.7, 1)

/// The ground with the light coming up from its lower right corner, amber and then blue.
func backdrop() -> CGImage {
    // From the back to the front, in pixels from the top left.
    let glows = [(colour: blue, x: 1060.0, y: 640.0, across: 330.0, up: 250.0, peak: 0.72),
                 (colour: amber, x: 780.0, y: 650.0, across: 340.0, up: 270.0, peak: 0.72)]
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    // A fixed noise under one level of grey where there is light, or its fading would show steps.
    var noise: UInt64 = 7
    for row in 0..<height {
        for column in 0..<width {
            var colour = [ground.red, ground.green, ground.blue]
            var isLit = false
            for glow in glows {
                let away = hypot((Double(column) + 0.5 - glow.x) / glow.across, (Double(row) + 0.5 - glow.y) / glow.up)
                guard away < 1 else { continue }
                isLit = true
                let strength = glow.peak * (1 + cos(.pi * away)) / 2
                for (channel, light) in [glow.colour.red, glow.colour.green, glow.colour.blue].enumerated() {
                    colour[channel] += (light - colour[channel]) * strength
                }
            }
            noise = noise &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let grain = isLit ? Double(noise >> 40) / Double(1 << 24) : 0.5
            for channel in 0..<3 { pixels[(row * width + column) * 4 + channel] = UInt8(min(255, 255 * colour[channel] + grain)) }
        }
    }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false,
                   intent: .defaultIntent)!
}

/// Words on a baseline counted from the top. The weight is a number, as in CSS.
func write(_ words: String, x: Double, baseline: Double, size: Double, weight: Double, tracking: Double, white: NSColor) {
    let weightAxis = 0x7767_6874 // "wght"
    let descriptor = NSFont.systemFont(ofSize: size).fontDescriptor.addingAttributes([.variation: [weightAxis: weight]])
    let line = NSAttributedString(string: words, attributes: [.font: NSFont(descriptor: descriptor, size: size)!,
                                                              .kern: tracking * size, .foregroundColor: white])
    let context = NSGraphicsContext.current!.cgContext
    context.textPosition = CGPoint(x: x, y: Double(height) - baseline)
    CTLineDraw(CTLineCreateWithAttributedString(line), context)
}

let ink = NSColor(srgbRed: 0.945, green: 0.949, blue: 0.965, alpha: 1)
let soft = NSColor(srgbRed: 0.78, green: 0.8, blue: 0.86, alpha: 1)
let light = backdrop()
let icon = NSImage(contentsOf: folder.appendingPathComponent("icon.png"))!

for (language, title, name) in [
    ("en", ["Say it.", "Your Mac writes it,", "and nobody else hears."], "Musita, free voice dictation for macOS"),
    ("es", ["Dilo.", "Tu Mac lo escribe", "y nadie más lo oye."], "Musita, dictado por voz gratis para macOS"),
] {
    let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
    let context = NSGraphicsContext.current!.cgContext
    context.draw(light, in: CGRect(x: 0, y: 0, width: width, height: height))
    for (index, (weight, tracking)) in [(800.0, -0.035), (480, -0.035), (200, -0.035)].enumerated() {
        write(title[index], x: 80, baseline: 162 + Double(index) * 106, size: 104, weight: weight, tracking: tracking, white: ink)
    }
    context.interpolationQuality = .high
    icon.draw(in: CGRect(x: 80, y: height - 504 - 64, width: 64, height: 64))
    write(name, x: 164, baseline: 548, size: 28.8, weight: 400, tracking: 0, white: soft)
    NSGraphicsContext.current!.flushGraphics()
    try picture.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("share-\(language).png"))
}
print("wrote", folder.path)
