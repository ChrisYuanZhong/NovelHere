import CoreGraphics

/// Space around a page's text, in points.
public struct PageInsets: Hashable, Sendable {
    public var top: CGFloat
    public var left: CGFloat
    public var bottom: CGFloat
    public var right: CGFloat

    public init(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

/// The page a chapter is laid out on: its size in points and the space around the text.
/// Coordinates on a page are UIKit's: origin at the top left, y downwards.
public struct PageSpec: Hashable, Sendable {
    /// The smallest text column a page is laid out with, either way, so a view that has no
    /// size yet cannot ask for a character per page.
    static let minimumTextSide: CGFloat = 32

    public var size: CGSize
    /// Everything between the page's edges and its text: the safe area, the reader's side
    /// margins (`ReaderAppearance.horizontalMargin`), room for a page number.
    public var insets: PageInsets

    public init(size: CGSize, insets: PageInsets) {
        self.size = size
        self.insets = insets
    }

    /// Where the text goes, in page coordinates.
    public var textRect: CGRect {
        CGRect(
            x: insets.left, y: insets.top,
            width: max(size.width - insets.left - insets.right, Self.minimumTextSide),
            height: max(size.height - insets.top - insets.bottom, Self.minimumTextSide))
    }
}
