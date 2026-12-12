import CoreGraphics
import CoreText
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A generated cover (PLAN decision 117) filling its frame: `BookCoverView` shows it for a
/// book without a cover of its own. Drawn by `GeneratedCoverLayout` at the screen's scale,
/// so its text and hairlines are sharp at every size, and the same drawing as the picture
/// Now Playing and the App Intents get (`GeneratedCover.image(pixelSize:)`).
struct GeneratedCoverView: View {
    let cover: GeneratedCover
    /// The corner the view is clipped to: the frame's corners follow it.
    var cornerRadius: CGFloat = 0
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let layout = GeneratedCoverLayouts.layout(
                of: cover, size: size, pixelScale: displayScale, cornerRadius: cornerRadius)
            context.withCGContext { layout.draw(in: $0) }
        }
    }
}

/// The layouts drawn lately, by cover, box, scale and corner: a row scrolled back into view,
/// or a canvas drawn again, is not set again. A layout is set where it is drawn, so a
/// generated cover is never a frame late: well under a millisecond for most titles, a few
/// for the longest a cover sets (`GeneratedCover.longestTitle`).
enum GeneratedCoverLayouts {
    private final class Entry {
        let layout: GeneratedCoverLayout
        init(_ layout: GeneratedCoverLayout) { self.layout = layout }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 300
        return cache
    }()

    static func layout(of cover: GeneratedCover, size: CGSize, pixelScale: CGFloat, cornerRadius: CGFloat)
        -> GeneratedCoverLayout
    {
        let key = key(of: cover, size: size, pixelScale: pixelScale, cornerRadius: cornerRadius)
        if let known = cache.object(forKey: key) { return known.layout }
        let layout = GeneratedCoverLayout(
            cover: cover, size: size, pixelScale: pixelScale, cornerRadius: cornerRadius,
            fonts: GeneratedCoverFonts.system)
        cache.setObject(Entry(layout), forKey: key)
        return layout
    }

    /// The cache's key: everything the layout depends on.
    static func key(of cover: GeneratedCover, size: CGSize, pixelScale: CGFloat, cornerRadius: CGFloat) -> NSString {
        let author = cover.author.map { "\u{1E}" + $0 } ?? ""
        return "\(cover.title)\(author)\u{1F}\(size.width)x\(size.height)@\(pixelScale)r\(cornerRadius)" as NSString
    }
}

/// The type of a generated cover: the system font, semibold for the title and regular for
/// the author, in its serif design (New York) for `.serif`. Both are always on the device;
/// Chinese, Japanese and Korean characters fall back to the system's own faces (PingFang,
/// Hiragino Sans, Apple SD Gothic Neo), so a cover never asks for a font download.
nonisolated enum GeneratedCoverFonts {
    static func system(_ face: GeneratedCover.Face, _ role: GeneratedCoverLayout.Role, _ size: CGFloat) -> CTFont {
        let font = UIFont.systemFont(ofSize: size, weight: role == .title ? .semibold : .regular)
        if face == .serif, let serif = font.fontDescriptor.withDesign(.serif) {
            return UIFont(descriptor: serif, size: size) as CTFont
        }
        return font as CTFont
    }
}

extension GeneratedCover {
    /// Now Playing's artwork for a book without a cover: 600 x 900 pixels, the size a
    /// cover's artwork is decoded at (900 on its longer side).
    nonisolated static let nowPlayingPixelSize = CGSize(width: 600, height: 900)

    /// The cover as an opaque picture `pixelSize` large, drawn as the app shows it (square
    /// corners: the system rounds the artwork itself). Safe off the main actor.
    nonisolated func image(pixelSize: CGSize) -> CGImage? {
        let width = Int(pixelSize.width.rounded()), height = Int(pixelSize.height.rounded())
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        // The layout draws from the top left, as UIKit does.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        GeneratedCoverLayout(
            cover: self, size: CGSize(width: width, height: height), pixelScale: 1, fonts: GeneratedCoverFonts.system
        )
        .draw(in: context)
        return context.makeImage()
    }

    /// `image(pixelSize:)` as PNG (sharp text on flat color, and small).
    nonisolated func pngData(pixelSize: CGSize) -> Data? {
        guard let image = image(pixelSize: pixelSize) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
