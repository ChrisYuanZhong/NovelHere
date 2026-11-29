import UIKit

/// The type a chapter is set in. PLAN 4.5's first listening build is plain text in the
/// system font at the reader's Dynamic Type size; themes, fonts and spacing settings are
/// the paged reader's (M4). Made on the main actor and handed to `ChapterRenderer`.
nonisolated struct ChapterStyle: Sendable, Equatable {
    var body: UIFont
    /// h1 ... h6.
    var headings: [UIFont]
    var lineSpacing: CGFloat
    var paragraphSpacing: CGFloat
    /// Images are decoded to at most this many pixels on their longer side: the reader's
    /// longer side in pixels, so no image is held larger than it can be shown, and turning
    /// the device does not set the chapter again.
    var imageMaxPixels: CGFloat

    init(sizeCategory: UIContentSizeCategory, displayScale: CGFloat, longerSide: CGFloat) {
        let traits = UITraitCollection(preferredContentSizeCategory: sizeCategory)
        // A little larger than `.body`, as reading text is (19 pt at the default size).
        body = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 19), compatibleWith: traits)
        let headingStyles: [UIFont.TextStyle] = [.title2, .title3, .headline, .headline, .headline, .headline]
        headings = headingStyles.map { style in
            let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
            let bold = font.fontDescriptor.withSymbolicTraits(.traitBold) ?? font.fontDescriptor
            return UIFont(descriptor: bold, size: 0)
        }
        lineSpacing = (body.pointSize * 0.45).rounded()
        paragraphSpacing = (body.pointSize * 0.75).rounded()
        imageMaxPixels = (longerSide * displayScale).rounded(.up)
    }

    func heading(level: Int) -> UIFont {
        headings[min(max(level, 1), headings.count) - 1]
    }
}
