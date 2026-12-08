import CoreGraphics
import CoreText
import Foundation

/// The space an image takes in a line, for a text column of a given size: its natural size
/// (`LayoutImage.naturalSize`), scaled down to fit its line's width and the column's height less
/// what the line needs besides the image (its descent and the line spacing), so the line
/// always fits a page. A missing image takes no space at all.
///
/// The same function sizes the images when a chapter is paginated (`LayoutString`) and when
/// a page is drawn (`PageFrame`), so both lay out the same lines.
enum ImageRun {
    /// An image this much of the column's height or more is shown on a page of its own.
    static let ownPageShare: CGFloat = 0.5

    static func size(of image: LayoutImage?, column: CGSize, style: TextStyle) -> CGSize {
        guard let image else { return .zero }
        let natural = image.naturalSize
        guard natural.width > 0, natural.height > 0 else { return .zero }
        let reserve = (CTFontGetDescent(style.body) + CTFontGetLeading(style.body) + style.lineSpacing).rounded(.up) + 1
        let scale = min(1, column.width / natural.width, max(column.height - reserve, 1) / natural.height)
        return CGSize(width: (natural.width * scale).rounded(.down), height: (natural.height * scale).rounded(.down))
    }

    /// Whether an attachment is shown on a page of its own in a column of this size.
    static func hasOwnPage(_ attachment: PlacedAttachment, column: CGSize, style: TextStyle) -> Bool {
        attachment.isAlone && size(of: attachment.image, column: column, style: style).height >= column.height * ownPageShare
    }

    /// The attributes that give the placeholder its space and name the image to draw there.
    static func attributes(for image: LayoutImage?, size: CGSize) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.coreTextRunDelegate: runDelegate(size)]
        if let image, size.width > 0, size.height > 0 { attributes[.readerLayoutImage] = image }
        return attributes
    }

    /// Adds the image runs of the attachments inside `range` to `string`, which holds the
    /// chapter's text from `range.lowerBound` on.
    static func addRuns(
        for attachments: [PlacedAttachment], in range: Range<Int>, to string: NSMutableAttributedString,
        column: CGSize, style: TextStyle
    ) {
        for attachment in attachments where range.contains(attachment.offset) {
            let location = attachment.offset - range.lowerBound
            let size = size(of: attachment.image, column: lineColumn(at: location, in: string, column: column), style: style)
            string.addAttributes(
                attributes(for: attachment.image, size: size),
                range: NSRange(location: attachment.offset - range.lowerBound, length: 1))
        }
    }

    /// The column as wide as the lines of the paragraph at `location` are: less its indents
    /// (the first line's or the others', whichever is larger) and its block insets, so a
    /// picture that shares its paragraph with text fits its line. A picture alone in its
    /// paragraph has none.
    static func lineColumn(at location: Int, in string: NSAttributedString, column: CGSize) -> CGSize {
        guard location < string.length,
              let style = string.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? PlatformParagraphStyle
        else { return column }
        let indents = max(style.firstLineHeadIndent, style.headIndent, 0) - min(style.tailIndent, 0)
        guard indents > 0 else { return column }
        return CGSize(width: max(column.width - indents, 1), height: column.height)
    }

    /// A run delegate for a box with its bottom on the baseline.
    private static func runDelegate(_ size: CGSize) -> CTRunDelegate {
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateVersion1,
            dealloc: { reference in Unmanaged<Metrics>.fromOpaque(reference).release() },
            getAscent: { reference in Unmanaged<Metrics>.fromOpaque(reference).takeUnretainedValue().size.height },
            getDescent: { _ in 0 },
            getWidth: { reference in Unmanaged<Metrics>.fromOpaque(reference).takeUnretainedValue().size.width })
        // Fails only for callbacks of an unknown version.
        return CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(Metrics(size)).toOpaque())!
    }

    /// What a run delegate answers, kept alive by the delegate.
    private final class Metrics {
        let size: CGSize

        init(_ size: CGSize) {
            self.size = size
        }
    }
}
