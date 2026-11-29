import UIKit

/// A book's image in the reader's text: at its own size, scaled down to the line's width
/// when wider, so a cover fills the page and a small ornament stays small. An attachment
/// without an image (its resource is missing or unreadable) takes no room at all, so the
/// chapter's text keeps its offsets (the U+FFFC stays) and nothing stands in for it.
nonisolated final class FittedImageAttachment: NSTextAttachment {
    /// The image's size in points; zero for one that is skipped.
    private let naturalSize: CGSize

    init(image: UIImage?) {
        naturalSize = image?.size ?? .zero
        super.init(data: nil, ofType: nil)
        // An empty image rather than none: without one TextKit draws a placeholder icon.
        self.image = image ?? UIImage()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("FittedImageAttachment is not decoded from archives")
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
        proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        guard naturalSize.width > 0, naturalSize.height > 0 else { return .zero }
        let width = min(naturalSize.width, proposedLineFragment.width)
        return CGRect(x: 0, y: 0, width: width, height: (naturalSize.height * width / naturalSize.width).rounded())
    }
}
