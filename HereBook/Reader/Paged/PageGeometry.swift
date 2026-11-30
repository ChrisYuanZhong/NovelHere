import CoreGraphics
import ReaderLayout
import UIKit

/// Where a page's text and its footer go (PLAN 4.5 pages, "insets"): inside the window's
/// safe area, so no line lies under the Dynamic Island, the status bar's place or the home
/// indicator, whether the reader's bars are shown or not (showing them never moves the
/// text); the appearance's side margins inside that, with a column no wider than is
/// comfortable to read on an iPad; and a footer line between the text and the bottom edge
/// of the safe area.
struct PageGeometry: Equatable {
    /// The page's size and the space around its text, for the layout engine.
    let spec: PageSpec
    /// The footer's line, in page coordinates.
    let footer: CGRect

    /// The widest text column, as on an iPad's full screen.
    static let maximumColumnWidth: CGFloat = 680
    /// Space between the safe area's top and the first line.
    static let topPadding: CGFloat = 12
    /// The least space at the bottom where the safe area leaves none (landscape on an iPad).
    static let minimumBottomPadding: CGFloat = 12
    static let footerHeight: CGFloat = 18
    /// Space between the last line and the footer.
    static let footerGap: CGFloat = 10

    init(size: CGSize, safeArea: UIEdgeInsets, margin: CGFloat) {
        let side = max(margin, (size.width - safeArea.left - safeArea.right - Self.maximumColumnWidth) / 2)
        let bottom = max(safeArea.bottom, Self.minimumBottomPadding)
        let insets = PageInsets(
            top: safeArea.top + Self.topPadding, left: safeArea.left + side,
            bottom: bottom + Self.footerHeight + Self.footerGap, right: safeArea.right + side)
        spec = PageSpec(size: size, insets: insets)
        footer = CGRect(
            x: insets.left, y: size.height - bottom - Self.footerHeight,
            width: max(size.width - insets.left - insets.right, 0), height: Self.footerHeight)
    }
}
