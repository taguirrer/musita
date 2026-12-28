import ImageIO
import SwiftUI

/// A copied image, small. Screenshots are megabytes: it is read in the background, at the size
/// it is shown, and kept for the next time.
struct ClipPicture<Placeholder: View>: View {
    let url: URL
    /// The longest side it is shown at, in points.
    let side: CGFloat
    var mode = ContentMode.fit
    /// Until it is read, or if it can't be.
    @ViewBuilder var placeholder: Placeholder
    @State private var loaded: NSImage?

    var body: some View {
        Group {
            if let picture = loaded ?? Thumbnails.kept(url, side) {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: mode)
            } else {
                placeholder
            }
        }
        .task(id: url) { loaded = await Thumbnails.load(url, side) }
    }
}

private enum Thumbnails {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    private static func key(_ url: URL, _ side: CGFloat) -> NSString { "\(Int(side)) \(url.path)" as NSString }

    static func kept(_ url: URL, _ side: CGFloat) -> NSImage? { cache.object(forKey: key(url, side)) }

    static func load(_ url: URL, _ side: CGFloat) async -> NSImage? {
        if let kept = kept(url, side) { return kept }
        return await Task.detached(priority: .userInitiated) {
            // Twice the points, for Retina.
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: side * 2]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let picture = NSImage(cgImage: image, size: .zero)
            cache.setObject(picture, forKey: key(url, side))
            return picture
        }.value
    }
}
