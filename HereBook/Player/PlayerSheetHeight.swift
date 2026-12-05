import SwiftUI

/// The full player's two heights (requests-10, decision 65): compact, which ends just under
/// Speed and Sleep Timer, and large (the whole player).
enum PlayerDetent: Equatable {
    case compact, large

    /// Any height but `.large` is the compact one: the sheet's selection comes back as
    /// `.height(h)` for whatever `h` was offered.
    init(_ detent: PresentationDetent) {
        self = detent == .large ? .large : .compact
    }

    func presentationDetent(compactHeight: CGFloat) -> PresentationDetent {
        self == .large ? .large : .height(compactHeight)
    }

    /// Whether the compact layout shows, and the presenter (the reader) is told compact: at
    /// the compact height, with no page pushed in the sheet's stack (which offers only the
    /// large height, modal), and not in iPhone landscape (the sheet shows full height there).
    static func showsCompactLayout(at detent: PlayerDetent, hasPushedPage: Bool, isLandscapePhone: Bool) -> Bool {
        detent == .compact && !hasPushedPage && !isLandscapePhone
    }
}

/// How tall the compact detent is: the sheet's top bar (grabber and the header row) plus
/// the compact column, at most 55% of the screen. The column is measured as laid out at
/// rest at compact (not while a drag or a settle has part of the large layout in it,
/// decision 76). A `.height` detent's sheet floats, drawn smaller than its layout (0.96 on an
/// iPhone 18 Pro, iOS 27.1), so the column is measured as a local size, never as a global
/// frame; the home indicator's band lies outside the detent's height.
enum PlayerSheetHeight {
    /// The compact column at the default text size before it is first measured: progress
    /// with its times (24), the three-button transport row (44), Speed and Sleep Timer (35),
    /// their two 16-point gaps and the column's 8 + 12 points of padding; measured 154 on
    /// the iPhone 18 Pro simulator (iOS 27.1), so the first open rises straight to 224.
    static let estimatedColumn: CGFloat = 154
    /// The top bar over the column: the grabber's band and the toolbar with the header row,
    /// 70 at the default text size and at the largest (measured, iOS 27.1: the toolbar does
    /// not grow, and the header stops at xxxLarge). Not measured per open: while the sheet
    /// is presented its first layouts give the toolbar the status bar's height too (122,
    /// 143 at AX5), and a detent changed by such a pass left the sheet at that height.
    static let bar: CGFloat = 70
    /// The compact detent stops here; the rest of the column is a swipe up away.
    static let maximumShare: CGFloat = 0.55
    /// SwiftUI's first layout of a sheet's content is a bogus 48 points wide in the probe
    /// app (in the player it is 260 wide with no viewport, which `FullPlayerView` drops):
    /// narrower layouts are not measurements.
    static let minimumMeasuredWidth: CGFloat = 200

    /// The column last measured in this process at each text size, so a later open rises
    /// straight to its final height.
    static var remembered: [DynamicTypeSize: CGFloat] = [:]
    /// The large height last measured in this process for each screen height, so the next
    /// open's layout follows a drag up from compact by the measured way (decision 76).
    static var rememberedLarge: [CGFloat: CGFloat] = [:]

    /// The compact detent as it would be now at `dynamicTypeSize`: with the column `measured`
    /// (the sheet's own, as laid out), else as last measured at this text size in this
    /// process, else the estimate. The sheet's detents and the pull's panel both take it here.
    static func currentCompact(column measured: CGFloat? = nil, dynamicTypeSize: DynamicTypeSize, screenHeight: CGFloat) -> CGFloat {
        compact(column: measured ?? remembered[dynamicTypeSize] ?? estimatedColumn, bar: bar, screenHeight: screenHeight)
    }

    static func accepts(width: CGFloat) -> Bool {
        width >= minimumMeasuredWidth
    }

    /// The detent's height: the bar and the column, rounded up to a point, capped at 55% of
    /// the screen (`screenHeight` 0: not known yet, no cap).
    static func compact(column: CGFloat, bar: CGFloat, screenHeight: CGFloat) -> CGFloat {
        let fit = (bar + column).rounded(.up)
        guard screenHeight > 0 else { return fit }
        return min(fit, (maximumShare * screenHeight).rounded(.down))
    }
}
