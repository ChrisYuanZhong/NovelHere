import SwiftUI

/// The full player's two heights (requests-10, decision 65): compact, which ends just under
/// Speed and Sleep Timer, and large (the whole player).
enum PlayerDetent: Equatable {
    case compact, large

    /// The large height as the player's sheet offers it. The system's own, but on an iPhone
    /// before iOS 26, where a sheet at that one pushes the screen under it back, scaled down
    /// with black around it: the pull's panel is part of that screen, so it shrank and jumped
    /// back as the sheet took its place. A height a pixel short of it leaves the screen alone.
    static let largeHeight: PresentationDetent = {
        if #available(iOS 26, *) { .large } else {
            UIDevice.current.userInterfaceIdiom == .phone ? .custom(NearlyLargeDetent.self) : .large
        }
    }()

    /// Any height but the large one is the compact one: the sheet's selection comes back as
    /// `.height(h)` for whatever `h` was offered.
    init(_ detent: PresentationDetent) {
        self = detent == Self.largeHeight || detent == .large ? .large : .compact
    }

    func presentationDetent(compactHeight: CGFloat) -> PresentationDetent {
        self == .large ? Self.largeHeight : .height(compactHeight)
    }

    /// Whether the compact layout shows, and the presenter (the reader) is told compact: at
    /// the compact height, with no page pushed in the sheet's stack (which offers only the
    /// large height, modal), and not in iPhone landscape (the sheet shows full height there).
    static func showsCompactLayout(at detent: PlayerDetent, hasPushedPage: Bool, isLandscapePhone: Bool) -> Bool {
        detent == .compact && !hasPushedPage && !isLandscapePhone
    }
}

/// The most a sheet can be, less a pixel (`PlayerDetent.largeHeight`).
private struct NearlyLargeDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        max(context.maxDetentValue - 1 / max(context.displayScale, 1), 0)
    }
}

/// How tall the compact detent is: the sheet's top bar (grabber and the header row) plus
/// the compact column, at most 55% of the screen. The top bar is the sheet's own, as an
/// earlier sheet measured it at rest at compact at this text size (`rememberedBar`, kept across
/// launches: `PlayerSheetMemory`), else as the bar itself was last laid out
/// (`PlayerSheetBar.contentTop`). The column is measured as laid out at
/// rest at compact (not while a drag or a settle has part of the large layout in it,
/// decision 76). A `.height` detent's sheet floats, drawn smaller than its layout (0.96 on an
/// iPhone 18 Pro, iOS 27.1), so the column is measured as a local size, never as a global
/// frame; the home indicator's band lies outside the detent's height.
enum PlayerSheetHeight {
    /// The compact column at the default text size before it is first measured: progress
    /// with its times (24), the three-button transport row (44), Speed and Sleep Timer (35),
    /// their two 16-point gaps and the column's 8 + 12 points of padding: a first guess that
    /// the column as laid out replaces (the panel's copy measures it before any pull).
    static let estimatedColumn: CGFloat = 154
    /// The top bar over the column (the grabber's band and the toolbar with the header row)
    /// where nothing live tells it: no sheet has been seen, in this launch or kept from an
    /// earlier one, and the pull's panel, whose copy of the player has the same bar, has not
    /// been laid out (Reduce Motion over the tab view, an iPad window with no panel, or the
    /// player opened before anything is listened to). A first guess that the live sheet
    /// replaces; no API gives a sheet's toolbar before one is laid out.
    static let estimatedBar: CGFloat = 70
    /// The compact detent stops here; the rest of the column is a swipe up away.
    static let maximumShare: CGFloat = 0.55
    /// SwiftUI's first layout of a sheet's content is a bogus 48 points wide in the probe
    /// app (in the player it is 260 wide with no viewport, which `FullPlayerView` drops):
    /// narrower layouts are not measurements.
    static let minimumMeasuredWidth: CGFloat = 200

    /// The column last measured at each text size, so a later open rises straight to its
    /// final height.
    static var remembered: [DynamicTypeSize: CGFloat] = [:]
    /// The large height last measured in this process for each screen height, so the next
    /// open's layout follows a drag up from compact by the measured way (decision 76).
    static var rememberedLarge: [CGFloat: CGFloat] = [:]
    /// The top bar as a sheet measured it at rest at compact, by text size
    /// (`FullPlayerView.barRested`), kept once that sheet has gone: a sheet keeps the bar it
    /// opened with, and so do the pull's panels that close it or take it under a finger,
    /// shaped from this too. (Measured and applied in the same sheet, a passing layout's
    /// bar, 122 or 143 points while the sheet came, once moved its detent and left it there.)
    static var rememberedBar: [DynamicTypeSize: CGFloat] = [:]

    /// The compact detent as it would be now at `dynamicTypeSize`: with the column `measured`
    /// (the sheet's own, as laid out), else as last measured at this text size, else the
    /// estimate; under the top bar an earlier sheet measured at this text size, else the bar as
    /// last laid out (`currentBar`). The sheet's detents and the pull's panel both take it here.
    static func currentCompact(column measured: CGFloat? = nil, dynamicTypeSize: DynamicTypeSize, screenHeight: CGFloat) -> CGFloat {
        compact(
            column: measured ?? remembered[dynamicTypeSize] ?? estimatedColumn,
            bar: currentBar(at: dynamicTypeSize, screenHeight: screenHeight), screenHeight: screenHeight)
    }

    /// The top bar at `dynamicTypeSize` as it would be now (`bar`), on the display's pixel grid
    /// (`measuredBar`).
    static func currentBar(at dynamicTypeSize: DynamicTypeSize, screenHeight: CGFloat) -> CGFloat {
        if let measured = rememberedBar[dynamicTypeSize] { return measured }
        let laidOut = PlayerSheetBar.shared.contentTop(screenHeight: screenHeight, isCard: FloatingSheet.drawsCards)
        let scale = AppWindow.current?.traitCollection.displayScale ?? 0
        return bar(
            measured: rememberedBar, laidOut: laidOut.map { scale > 0 ? ($0 * scale).rounded() / scale : $0 },
            at: dynamicTypeSize)
    }

    /// The top bar at `dynamicTypeSize`: as a sheet measured it there, else as the bar was last
    /// laid out, else the estimate.
    static func bar(
        measured: [DynamicTypeSize: CGFloat], laidOut: CGFloat?, at dynamicTypeSize: DynamicTypeSize
    ) -> CGFloat {
        measured[dynamicTypeSize] ?? laidOut ?? estimatedBar
    }

    /// The top bar as the player's scroll view is laid out at rest at compact: what of the
    /// sheet's height (the detent, `compactHeight`) its container (`container`) does not get,
    /// on the display's pixel grid (measured on the iPhone 18 Pro simulator: 144 points under
    /// a 214-point detent, 708 under the 778-point large sheet, and 708 still in the passing
    /// layout that gives the toolbar the status bar's height too; the scroll view's insets,
    /// the home indicator's 34 points included, say nothing of it). Nil unless the container
    /// and the bar both have some height. On the pixel grid because the floating sheet lays
    /// itself out off it (224.06 at a 224-point detent) and `compact` rounds up: a reading a
    /// hair past 70 would make every later sheet a point taller.
    static func measuredBar(container: CGFloat, compactHeight: CGFloat, displayScale: CGFloat) -> CGFloat? {
        let bar = compactHeight - container
        guard displayScale > 0, container > 0, bar > 0 else { return nil }
        return (bar * displayScale).rounded() / displayScale
    }

    static func accepts(width: CGFloat) -> Bool {
        width >= minimumMeasuredWidth
    }

    /// The player's height as a card in the middle of the screen before it is first measured
    /// at a text size: a 56-point bar over a 696.5-point column at the default text size
    /// (iPad Air 11-inch simulator, iPadOS 18.6, a book read with an on-device voice), so the
    /// first open comes at its height there.
    static let estimatedCard: CGFloat = 753
    /// The player's height as a card in the middle of the screen, last measured in this
    /// process at each text size, so a later open comes at its height (`PlayerCardSizing`).
    static var rememberedCard: [DynamicTypeSize: CGFloat] = [:]

    /// The height that shows the whole player in a card in the middle of the screen: its top
    /// bar (what of the card's height, `sheet`, the scroll view's container does not get) and
    /// the column, rounded up to a point. Nil unless the card has a bar: its first layout,
    /// at the window's size before it is presented, gives the container the whole height
    /// (measured on the iPad Air 11-inch simulator, iPadOS 18.6: a 56-point bar over a
    /// 696.5-point column at the default text size).
    static func cardHeight(sheet: CGFloat, container: CGFloat, column: CGFloat) -> CGFloat? {
        guard container > 0, column > 0, sheet > container else { return nil }
        return (sheet - container + column).rounded(.up)
    }

    /// The detent's height: the bar and the column, rounded up to a point, capped at 55% of
    /// the screen (`screenHeight` 0: not known yet, no cap).
    static func compact(column: CGFloat, bar: CGFloat, screenHeight: CGFloat) -> CGFloat {
        let fit = (bar + column).rounded(.up)
        guard screenHeight > 0 else { return fit }
        return min(fit, (maximumShare * screenHeight).rounded(.down))
    }
}
