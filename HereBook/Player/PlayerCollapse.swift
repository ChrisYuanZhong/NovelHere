import SwiftUI

/// How the full player's column goes between its two heights (decision 65's animation,
/// revised by requests-11 decision 71: the collapse is the expand played backwards).
///
/// Expanding (compact → large, once the swipe up is let go), the cover and title block's
/// room opens from nothing in `animation`, so progress, the moves and Speed and Sleep Timer
/// slide down; Previous / Next Chapter open under the moves; the voice, cloud status and
/// buffer bar fade in under them; and the cover fades in last, once its room is open
/// (`coverFadeIn`). Measured on the iPhone 18 Pro simulator (iOS 27.2, default text size),
/// the room opens while the sheet rises its last 100 points or so: about 3.3 points of room
/// for each point the sheet moves.
///
/// Collapsing runs that backwards, following the sheet's height while a finger drags the
/// large sheet down (`PlayerSheetDrag`): over the first `fadeTravel` points the cover and
/// title block fade out with their room still whole, so nothing of them is ever cut by its
/// closing edge; over the next `closingTravel` points that room and the chapter buttons' row
/// close, the paddings tighten and the voice, cloud status and buffer bar fade out, so the
/// controls slide up toward the top bar while the sheet starts down (measured: about 2.3
/// points up for each point down at the default text size, 3.5 at AX5, as the expand slid them
/// down); after that the compact column rides the sheet down, the title row in the top bar
/// (`FullPlayerView.looksCompact`). The room is closed by the sheet's midpoint, so a drag let
/// go toward compact has nothing left to close: the compact layout comes in as it is, and the
/// sheet comes down whole to its compact height.
///
/// Let go toward compact sooner (a short flick: the system takes one let go after about 50
/// points to compact), what is left closes in `animation`, after the cover has gone if it had
/// not (`closingAfterFade`); the compact height follows the column as laid out meanwhile, past
/// its 55% cap (`PlayerSheetHeight`), so the sheet comes down with the closing room and the
/// controls never pass its bottom edge. Let go back at large, the room opens again in
/// `animation` and the cover fades in after it (`coverFadeIn`). Under Reduce Motion nothing
/// follows the drag and both changes are immediate.
///
/// The drag is followed, rather than the release animated alone, because the system moves
/// the sheet on its own as soon as the finger lifts, while the app's first frames after a
/// change of height can come late (measured on the iPhone 18 Pro simulator, iOS 27.2: about
/// 85 ms after the release over the reader, up to 150 ms at AX5, 40 ms over the library, with
/// the sheet a third of the way down by then). Whatever the app last drew rides down with the sheet meanwhile:
/// a large layout still whole at the release carried the controls below the sheet's edge.
enum PlayerCollapse {
    /// Both directions' change of layout (the expand's, as decision 65 built it).
    static let animation = Animation.smooth(duration: 0.35)
    /// A drag down from large: the cover and title block fade out over the sheet's first
    /// points, their room held open.
    static let fadeTravel: CGFloat = 20
    /// Then their room closes over the next points: the expand's room opens over the sheet's
    /// last 100 points or so.
    static let closingTravel: CGFloat = 100
    /// Expanding, the cover fades in once the column's height animation (0.35 s) is nearly
    /// done, so it never shows over controls still on their way down; let go back at large
    /// after a drag, the same.
    static let headerFadeDelay: Double = 0.3
    static let coverFadeIn = Animation.easeIn(duration: 0.2).delay(headerFadeDelay)
    /// Let go toward compact with the cover not yet faded by the drag (a flick of a few
    /// points), it goes at once and quickly, and the room waits for it.
    static let coverFadeOutDuration: Double = 0.1
    static let coverFadeOut = Animation.easeOut(duration: coverFadeOutDuration)
    static let closingAfterFade = animation.delay(coverFadeOutDuration)

    /// The column's paddings and spacing at the large height and at compact.
    static let topPadding: (large: CGFloat, compact: CGFloat) = (24, 8)
    static let bottomPadding: (large: CGFloat, compact: CGFloat) = (24, 12)
    static let spacing: (large: CGFloat, compact: CGFloat) = (24, 16)

    /// How far a sheet `travel` points below its large height has taken the large layout,
    /// `span` being the way from large to compact: `fade`, 0 to 1 over the first `fadeTravel`
    /// points, then `collapse`, 0 to 1 over the next `closingTravel`. Both are done by half
    /// of the span, the two stretches shortened in proportion when the span is shorter.
    static func progress(travel: CGFloat, span: CGFloat) -> (fade: CGFloat, collapse: CGFloat) {
        guard span > 1, travel > 0 else { return (0, 0) }
        let way = travel / min(fadeTravel + closingTravel, span / 2)
        let fadeShare = fadeTravel / (fadeTravel + closingTravel)
        return (clamp(way / fadeShare), clamp((way - fadeShare) / (1 - fadeShare)))
    }

    /// The opacity of what is whole at large and gone at compact: 1 at 0, 0 at 1.
    static func opacity(_ progress: CGFloat) -> Double {
        Double(1 - clamp(progress))
    }

    /// A length between its large value (`collapse` 0) and its compact one (1).
    static func interpolate(_ values: (large: CGFloat, compact: CGFloat), _ collapse: CGFloat) -> CGFloat {
        values.large + (values.compact - values.large) * clamp(collapse)
    }

    private static func clamp(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}

/// How far a drag down from the large height has taken the large layout toward compact
/// (`PlayerCollapse`): at rest at large, nothing; fed the sheet's layout height as it changes.
/// The large height is the most the sheet measured since the large layout last showed: after
/// a swipe up the sheet's reports only grow until it rests (the system does not stretch it
/// past large), so nothing counts as a drag before a report shrinks again.
struct PlayerSheetDrag: Equatable {
    /// The sheet's height at rest at large, as measured; 0 before the first report.
    private(set) var largeHeight: CGFloat = 0
    /// How far the cover and title block have faded: 0 whole, 1 gone. Their room starts
    /// closing only once they are gone.
    private(set) var fade: CGFloat = 0
    /// How far their room and the chapter buttons' row have closed: 0 at rest at large, 1
    /// closed, the controls in their compact places.
    private(set) var collapse: CGFloat = 0

    var isAtRest: Bool { fade == 0 && collapse == 0 }

    /// A report of the sheet's height. `follows`: the large layout shows and a drag can take
    /// it to compact (portrait, compact width, no page pushed, no Reduce Motion); otherwise
    /// it starts over.
    mutating func measured(height: CGFloat, compactHeight: CGFloat, follows: Bool) {
        guard follows else {
            self = PlayerSheetDrag()
            return
        }
        guard height < largeHeight else {
            largeHeight = height
            fade = 0
            collapse = 0
            return
        }
        (fade, collapse) = PlayerCollapse.progress(travel: largeHeight - height, span: largeHeight - compactHeight)
    }

    /// From a drag back to rest at large (the sheet let go above the midpoint): the layout
    /// opens again, animated, where the drag's own steps are not.
    func returnsToRest(from previous: PlayerSheetDrag) -> Bool {
        isAtRest && !previous.isAtRest
    }
}

/// Shows `fraction` of its content's height, the content laid out whole from the top (clip
/// it to hide the rest); animatable, so a change of `fraction` slides what is under it.
struct RevealedHeight: Layout {
    var fraction: CGFloat

    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: size.height * min(max(fraction, 0), 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let size = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        content.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }
}
