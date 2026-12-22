import CoreGraphics

/// A picture theme's picture behind a page: the picture as decoded (up to the screen's longer
/// side and more) and, once made (`fitted(to:scale:)`), the part of it a page shows at the
/// page's own pixels. Scaling the whole picture down is the costly part of drawing a page, and
/// the pages of a book are all one size: it is done once, off the main thread, and every page
/// then copies its pixels. Until then, and for a page of another size, a page scales the
/// picture itself, so it looks the same either way.
public struct PageBackdrop: Sendable {
    private struct Fitted: Sendable {
        let image: CGImage
        let size: CGSize
        let scale: CGFloat
    }

    /// The whole picture.
    public let picture: CGImage
    private var fitted: Fitted?

    public init(_ picture: CGImage) {
        self.picture = picture
    }

    /// The picture is ready for pages of `size` points at `scale`.
    public func isFitted(to size: CGSize, scale: CGFloat) -> Bool {
        fitted.map { $0.size == size && $0.scale == scale } ?? false
    }

    /// The same picture, cropped and scaled for pages of `size` points at `scale`; as it is
    /// when no bitmap of that size can be made.
    public func fitted(to size: CGSize, scale: CGFloat) -> PageBackdrop {
        guard let bitmap = PageBitmap(size: size, scale: scale, isWide: isWide, isOpaque: false) else { return self }
        drawFilling(CGRect(origin: .zero, size: size), context: bitmap.context)
        guard let image = bitmap.context.makeImage() else { return self }
        var backdrop = self
        backdrop.fitted = Fitted(image: image, size: size, scale: scale)
        return backdrop
    }

    /// The picture has colors sRGB does not.
    var isWide: Bool { picture.colorSpace?.isWideGamutRGB == true }

    /// Draws the picture over a page of `size`, upright in a y-down context: its pixels as
    /// they are when it was fitted to that page at the context's scale.
    func draw(over size: CGSize, in context: CGContext) {
        guard let fitted, fitted.size == size, fitted.scale == abs(context.ctm.a) else {
            drawFilling(CGRect(origin: .zero, size: size), context: context)
            return
        }
        let rect = CGRect(
            x: 0, y: 0, width: CGFloat(fitted.image.width) / fitted.scale, height: CGFloat(fitted.image.height) / fitted.scale)
        context.saveGState()
        context.translateBy(x: 0, y: rect.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(fitted.image, in: rect)
        context.restoreGState()
    }

    /// The picture scaled to cover `rect`, centered, upright in a y-down context.
    private func drawFilling(_ rect: CGRect, context: CGContext) {
        guard picture.width > 0, picture.height > 0 else { return }
        let scale = max(rect.width / CGFloat(picture.width), rect.height / CGFloat(picture.height))
        let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        let filled = CGRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        context.saveGState()
        context.translateBy(x: 0, y: rect.maxY + rect.minY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(picture, in: filled)
        context.restoreGState()
    }
}

/// A bitmap the size of a page, its context in the page's coordinates (origin at the top left,
/// y downward), in the pixel layout the screen takes as it is.
struct PageBitmap {
    let context: CGContext

    /// Nil for a page without pixels, or when there is no memory for them. `isWide`: Display P3
    /// rather than sRGB.
    init?(size: CGSize, scale: CGFloat, isWide: Bool, isOpaque: Bool) {
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        let alpha: CGImageAlphaInfo = isOpaque ? .noneSkipFirst : .premultipliedFirst
        guard width > 0, height > 0, let space = CGColorSpace(name: isWide ? CGColorSpace.displayP3 : CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        self.context = context
    }
}
