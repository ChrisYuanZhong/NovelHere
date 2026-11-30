import CoreGraphics
import CoreModel

/// A picture theme's veil (PLAN 4.5 "custom ... image"): the theme's text colour is chosen
/// for the picture's average colour, so over the picture's brightest (or darkest) parts it
/// can be unreadable. The picture is drawn under a layer of the palette's background, just
/// opaque enough that the text reaches WCAG AA (4.5:1) on all but the most extreme 2% of the
/// picture; a picture that is even enough already is left as it is.
public enum ThemePictureVeil {
    /// The share of the picture's samples allowed under 4.5:1 (small highlights, a sun).
    static let exemptShare = 0.02
    /// The side of the grid the picture is sampled at.
    static let sampleSide = 48
    /// The veil's opacity is found in steps of this size.
    static let opacityStep = 0.05

    /// The picture with its veil drawn in, at the picture's own size; the picture itself
    /// when it needs none, or when it cannot be drawn.
    public static func veiled(_ image: CGImage, palette: ReaderPalette) -> CGImage {
        guard let samples = samples(of: image, on: palette.background) else { return image }
        let opacity = opacity(over: samples, palette: palette)
        guard opacity > 0, let context = bitmap(width: image.width, height: image.height) else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let background = palette.background
        fill(context, with: background, opacity: 1, in: bounds)
        context.draw(image, in: bounds)
        fill(context, with: background, opacity: opacity, in: bounds)
        return context.makeImage() ?? image
    }

    /// The least opacity, in steps, at which the veiled samples give the text 4.5:1 apart
    /// from the exempt share. A fully opaque veil is the palette's own background, which
    /// reaches it by construction.
    static func opacity(over samples: [ReaderColor], palette: ReaderPalette) -> Double {
        let allowed = Int(Double(samples.count) * exemptShare)
        let steps = Int((1 / opacityStep).rounded())
        for step in 0..<steps {
            let opacity = Double(step) * opacityStep
            let failing = samples.lazy.filter { sample in
                ReaderPalette.contrast(palette.text, blend(palette.background, over: sample, opacity: opacity))
                    < ReaderPalette.minimumContrast
            }.count
            if failing <= allowed { return opacity }
        }
        return 1
    }

    /// `top` at `opacity` over `bottom`, as a context draws it: per component in sRGB.
    static func blend(_ top: ReaderColor, over bottom: ReaderColor, opacity: Double) -> ReaderColor {
        func mix(_ upper: Double, _ lower: Double) -> Double { upper * opacity + lower * (1 - opacity) }
        return ReaderColor(red: mix(top.red, bottom.red), green: mix(top.green, bottom.green), blue: mix(top.blue, bottom.blue))
    }

    /// The picture's colours on a small grid, over the theme's colour as the page draws it;
    /// nil when it cannot be drawn.
    static func samples(of image: CGImage, on background: ReaderColor) -> [ReaderColor]? {
        let side = sampleSide
        guard let context = bitmap(width: side, height: side), let data = context.data else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        fill(context, with: background, opacity: 1, in: bounds)
        context.interpolationQuality = .medium
        context.draw(image, in: bounds)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<(side * side)).map { index in
            ReaderColor(
                red: Double(bytes[index * 4]) / 255, green: Double(bytes[index * 4 + 1]) / 255,
                blue: Double(bytes[index * 4 + 2]) / 255)
        }
    }

    private static func fill(_ context: CGContext, with color: ReaderColor, opacity: Double, in rect: CGRect) {
        context.setFillColor(CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: opacity))
        context.fill(rect)
    }

    /// An opaque sRGB bitmap: a theme picture fills the page, and any transparency in it
    /// shows the theme's colour, which is drawn first.
    static func bitmap(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }
}
