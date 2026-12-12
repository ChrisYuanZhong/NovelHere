import SwiftUI
import UIKit

extension View {
    /// On an iPad, keeps this list or form to a centered column in a wide window
    /// (`ReadableWidth`). Every iPhone, and narrower iPad windows, keep the full width.
    func readableWidth() -> some View {
        modifier(ReadableWidth())
    }
}

/// A centered column for the lists and forms of 书架, 听书 and 设置 on an iPad (the iPad check
/// of PLAN M9): in a 13-inch window their rows, sliders and progress bars ran the whole width,
/// 1,300 points in landscape. Safe-area padding on each page's own list, from that list's
/// own width, keeps its rows at most as wide as the reader's widest text column, while its
/// background still fills the window and the whole width scrolls. Not set higher up (the
/// navigation stack): safe-area padding does not reach the pages a stack shows, and content
/// margins, which do, reach the sheets presented from them too (the Add Voice sheet came up
/// empty). The same page in a sheet or a narrow window (Split View, Slide Over, a small
/// Stage Manager window) gets no padding.
struct ReadableWidth: ViewModifier {
    /// The widest rows: the reader's widest text column.
    static let maximumWidth = PageGeometry.maximumColumnWidth
    /// The side margin an inset grouped list keeps inside the padding on an iPad.
    static let listMargin: CGFloat = 20

    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.horizontal, Self.padding(forWidth: width, idiom: UIDevice.current.userInterfaceIdiom))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// The padding on either side of a list `width` points wide: none on an iPhone, and none
    /// where the rows are no wider than the column anyway.
    static func padding(forWidth width: CGFloat, idiom: UIUserInterfaceIdiom) -> CGFloat {
        guard idiom == .pad else { return 0 }
        return max(0, ((width - maximumWidth) / 2 - listMargin).rounded(.down))
    }
}
