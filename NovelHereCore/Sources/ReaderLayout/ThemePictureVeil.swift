import CoreGraphics
import CoreModel

/// A picture theme's veil (PLAN 4.5 "custom ... image"): the theme's text color is chosen
/// for the picture's average color, so over the picture's brightest (or darkest) parts it
/// can be unreadable. The picture is drawn under a layer of black for light text, of white
/// for dark text, just opaque enough that the text reaches WCAG AA (4.5:1) on all but the
/// most extreme 2% of the picture; a picture that is even enough already is left as it is.
///
/// Black and white, not the average color: the text may read at barely 4.5:1 on that one, so
/// a veil of it had to hide a picture with brighter parts altogether.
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
        fill(context, with: palette.background, opacity: 1, in: bounds)
        context.draw(image, in: bounds)
        fill(context, with: color(for: palette), opacity: opacity, in: bounds)
        return context.makeImage() ?? image
    }

    /// The veil's color: away from the text's.
    static func color(for palette: ReaderPalette) -> ReaderColor {
        palette.isDark ? ReaderColor(hex: 0x000000) : ReaderColor(hex: 0xFFFFFF)
    }

    /// The least opacity, in steps, at which the veiled samples give the text 4.5:1 apart
    /// from the exempt share. A text color of the user's that has it under no veil short of
    /// an opaque one (a mid-tone; the sheet notes its low contrast) gets the veil black or
    /// white text would need: the picture they chose stays in sight.
    static func opacity(over samples: [ReaderColor], palette: ReaderPalette) -> Double {
        if let opacity = opacity(over: samples, text: palette.text, veil: color(for: palette)) { return opacity }
        let strongest = palette.isDark ? ReaderColor(hex: 0xFFFFFF) : ReaderColor(hex: 0x000000)
        return opacity(over: samples, text: strongest, veil: color(for: palette)) ?? 0
    }

    private static func opacity(over samples: [ReaderColor], text: ReaderColor, veil: ReaderColor) -> Double? {
        let allowed = Int(Double(samples.count) * exemptShare)
        let steps = Int((1 / opacityStep).rounded())
        return (0..<steps).lazy.map { Double($0) * opacityStep }.first { opacity in
            let failing = samples.lazy.filter { sample in
                ReaderPalette.contrast(text, blend(veil, over: sample, opacity: opacity)) < ReaderPalette.minimumContrast
            }.count
            return failing <= allowed
        }
    }

    /// `top` at `opacity` over `bottom`, as a context draws it: per component in sRGB.
    static func blend(_ top: ReaderColor, over bottom: ReaderColor, opacity: Double) -> ReaderColor {
        func mix(_ upper: Double, _ lower: Double) -> Double { upper * opacity + lower * (1 - opacity) }
        return ReaderColor(red: mix(top.red, bottom.red), green: mix(top.green, bottom.green), blue: mix(top.blue, bottom.blue))
    }

    /// The picture's colors on a small grid, over the theme's color as the page draws it;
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
    /// shows the theme's color, which is drawn first.
    static func bitmap(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }
}
