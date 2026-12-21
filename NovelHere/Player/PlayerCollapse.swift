import SwiftUI
import UIKit

/// How the full player's column goes between its two heights: one function of the sheet's
/// height, followed both ways while a finger drags the sheet and as the sheet settles once
/// let go (requests-12 decision 76; the expand of decision 65 and the collapse of decision 74
/// before it).
///
/// The sheet's `travel` is how far it is from its compact height (0) to its large one (1),
/// measured from its layout height as it changes (`PlayerSheetTravel`). The large layout's
/// share of the column, `progress`, is the travel itself, and the column's rooms open in step
/// with it, so each row's place in the sheet changes at a steady rate: the difference between
/// its places at the two heights, less than the sheet's own change of height. Every element
/// so moves only the way the sheet does, down with it as it goes down and up with it as it
/// goes up, never back against it (the owner's request: with the progress the travel
/// squared, the rooms opened up to 1.6 times as fast as the sheet moved near large, and going
/// down Play first rose about 50 points, then followed the sheet). A row the large layout
/// puts lower on the screen than the compact one does (Speed and Sleep Timer under a Play
/// First notice on a small screen, or at the largest text sizes, where the large column
/// runs past the screen) has to rise going down; it rises steadily, by about that much.
///
/// At each progress (0 compact, 1 large):
/// - the cover and title block's room opens from nothing in step with it, and the cover and
///   title block grow into it from its top, scaled to fit it whole, so they never pass its
///   edge or show over the controls; they fade in over the first fifth (`headerOpacity`);
/// - the paddings and the spacing widen (`length`);
/// - Previous / Next Chapter's room opens under the moves in step with it, and the row grows
///   into it from its top, scaled to fit it whole, as the cover does, fading in over the
///   last fifth, so no part of it is ever cut by its room's edge (`chapterRoom`,
///   `chapterOpacity`);
/// - the voice, cloud status and buffer bar fade in over the last 40% (`lowerOpacity`);
/// - the compact header in the top bar (and, with Show Sentence as Lyrics off, the state's
///   word between the times, its room closing with it) fades out over the first fifth
///   (`barOpacity`).
///
/// The pull's panel, which takes the sheet's place while it moves (decision 82), lays the
/// player out for its own height in the frame it draws it in. Where the system moves the
/// sheet (a drag the panel declines), let go, the system moves the sheet on to its height in
/// a spring of its own while the app's layout sees only the final height; the layout then
/// goes with the sheet as drawn, frame by frame, through the same function: each frame is
/// laid out for the height the sheet will be drawn at when the frame shows, read from the
/// system's own spring (`PlayerSheetMotion`), so the layout is where the sheet is however
/// late the spring began or a frame comes. The app draws nothing while the update that
/// reported the release runs (over the reader about 100 ms in the simulator), but the sheet
/// waits for it too: its spring begins once that update is committed, from the height let go
/// at, where the layout already is. Under Reduce Motion nothing follows the drag: the layout
/// changes once, at the change of height.
enum PlayerCollapse {
    /// A change of height the layout does not follow (iPhone landscape, where the sheet shows
    /// full height whatever its detent, and regular width): decision 65's expand timing.
    static let animation = Animation.smooth(duration: 0.35)

    /// The column's paddings and spacing at the large height and at compact.
    static let topPadding: (large: CGFloat, compact: CGFloat) = (24, 8)
    static let bottomPadding: (large: CGFloat, compact: CGFloat) = (24, 12)
    static let spacing: (large: CGFloat, compact: CGFloat) = (24, 16)

    /// Over the first fifth of the progress the cover and title block fade in and the top
    /// bar's compact header fades out.
    static let headerFade: CGFloat = 0.2
    /// The chapter buttons fade in over the last 20% of the progress, drawn at 80% of their
    /// size and more (`chapterRoom`).
    static let chapterFadeStart: CGFloat = 0.8
    /// The voice, cloud status and buffer bar fade in over the last 40%.
    static let lowerFadeStart: CGFloat = 0.6

    /// The sheet's travel at `height`: 0 at the compact height and below it, 1 at the large
    /// height and above it, each end exactly within half a point (the sheet at rest at a
    /// 224-point detent reports 224.06); nil when the two heights are not known apart.
    static func travel(height: CGFloat, compact: CGFloat, large: CGFloat) -> CGFloat? {
        guard large - compact >= 1 else { return nil }
        if height <= compact + restSlack { return 0 }
        if height >= large - restSlack { return 1 }
        return clamp((height - compact) / (large - compact))
    }

    /// How near a height a report counts as the sheet at it.
    static let restSlack: CGFloat = 0.5

    /// The large layout's share of the column at a travel: the travel itself, so no room in
    /// the column opens faster than the sheet moves (`PlayerCollapse`).
    static func progress(travel: CGFloat) -> CGFloat {
        clamp(travel)
    }

    /// The cover and title block's room, as a share of their height, and the scale they are
    /// drawn at in it.
    static func headerShare(_ progress: CGFloat) -> CGFloat {
        clamp(progress)
    }

    static func headerOpacity(_ progress: CGFloat) -> Double {
        Double(clamp(progress / headerFade))
    }

    /// The top bar's compact header, and the state's word between the times when the title
    /// block does not say it.
    static func barOpacity(_ progress: CGFloat) -> Double {
        Double(1 - clamp(progress / headerFade))
    }

    /// The state's word's room in the time row, as a share of its line when it has one of its
    /// own (the larger text sizes): closing as the word fades, so the row under it rises with
    /// the fade instead of jumping when the word goes (`barOpacity`).
    static func barRoom(_ progress: CGFloat) -> CGFloat {
        1 - clamp(progress / headerFade)
    }

    /// Whether what fades with `barOpacity` is there at all: until it has faded out and its
    /// room has closed (the state's word then leaves the time row; the top bar's header stays,
    /// transparent).
    static func showsBarHeader(_ progress: CGFloat) -> Bool {
        progress < headerFade
    }

    /// The chapter buttons' room, as a share of their row's height, and the scale the row is
    /// drawn at in it.
    static func chapterRoom(_ progress: CGFloat) -> CGFloat {
        clamp(progress)
    }

    static func chapterOpacity(_ progress: CGFloat) -> Double {
        Double(clamp((progress - chapterFadeStart) / (1 - chapterFadeStart)))
    }

    static func lowerOpacity(_ progress: CGFloat) -> Double {
        Double(clamp((progress - lowerFadeStart) / (1 - lowerFadeStart)))
    }

    /// A length between its compact value (progress 0) and its large one (1).
    static func length(_ values: (large: CGFloat, compact: CGFloat), at progress: CGFloat) -> CGFloat {
        values.compact + (values.large - values.compact) * clamp(progress)
    }

    private static func clamp(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}

/// The sheet's travel between its heights as the layout follows it (decision 76).
enum PlayerSheetTravel {
    /// The large height before it is first measured is the screen less the status bar's band
    /// above the sheet and the home indicator's below it (`largeInset(screenHeight:)`: on the iPhone 18 Pro
    /// simulator, iOS 27.2, 874 − 778 = 62 + 34, the window's safe area). This is that
    /// simulator's, for when the window's safe area cannot be read.
    static let estimatedLargeInset: CGFloat = 96

    /// The large sheet's inset from the height of a screen `screenHeight` tall on this device:
    /// the window's safe area above and below (an iPhone 15 Pro's status bar band is 59, not
    /// 62); an iPad's card's, from the safe area's top down to the card's own bottom, as at
    /// compact (iPad Air 11-inch simulator, iPadOS 27: 32 above, 20 below, either orientation).
    @MainActor static func largeInset(screenHeight: CGFloat) -> CGFloat {
        guard let insets = WindowSafeArea.insets, insets.top > 0 else { return estimatedLargeInset }
        guard FloatingSheet.drawsCards else { return insets.top + insets.bottom }
        let card = FloatingSheet.learned[screenHeight].flatMap { $0.isCard ? $0.bottom : nil }
        return insets.top + screenHeight - (card ?? screenHeight - FloatingSheet.estimatedCardBottomGap)
    }

    /// The sheet's large layout height: as measured, else the screen less `inset`; nil when
    /// neither is known.
    static func largeHeight(
        measured: CGFloat?, screenHeight: CGFloat, inset: CGFloat = estimatedLargeInset
    ) -> CGFloat? {
        if let measured { return measured }
        return screenHeight > inset ? screenHeight - inset : nil
    }

    /// The large layout height as it would be now on a screen `screenHeight` tall: `measured`
    /// (the sheet's own), else as last measured for that screen in this process, else the
    /// screen less this device's inset. The sheet's layout and the pull's panel both take it
    /// here.
    @MainActor static func currentLarge(measured: CGFloat? = nil, screenHeight: CGFloat) -> CGFloat? {
        largeHeight(
            measured: measured ?? PlayerSheetHeight.rememberedLarge[screenHeight], screenHeight: screenHeight,
            inset: largeInset(screenHeight: screenHeight))
    }
}

/// How the layout's travel follows the sheet's reports (decision 76). A report of the
/// sheet's layout height while nothing animates it is a finger's step (or a change made at
/// once): the layout goes there as it comes. A report while the system animates the sheet's
/// height is the sheet let go, settling there: the layout then goes with the sheet as drawn,
/// frame by frame (`frame`), only ever toward where the sheet settles and never past it (the
/// system's spring overshoots a little), until the spring is over (`settled`). A later
/// report ends a settle under way.
struct PlayerSheetFollow: Equatable {
    /// The travel the layout shows.
    private(set) var travel: CGFloat
    /// While the sheet settles: the travel it started from and the one it settles at.
    private(set) var settle: Settle?

    struct Settle: Equatable {
        var from: CGFloat
        var to: CGFloat
    }

    init(travel: CGFloat) {
        self.travel = travel
    }

    /// What a report asks of the frame clock that follows a settle.
    enum Change: Equatable {
        /// Nothing new: a settle under way goes on.
        case none
        /// No settle: stop following frames (the travel may have changed).
        case still
        /// A settle begins: follow the sheet's frames.
        case settle
    }

    var isSettling: Bool { settle != nil }

    /// The sheet reported at `next`; `animating`: the system is moving it there on its own.
    mutating func report(_ next: CGFloat, animating: Bool) -> Change {
        if animating {
            if let settle, settle.to == next { return .none }
            guard next != travel else {
                // Nothing to go through (the compact height itself moving, at compact).
                settle = nil
                return .still
            }
            settle = Settle(from: travel, to: next)
            return .settle
        }
        settle = nil
        travel = next
        return .still
    }

    /// A frame of the settle: the sheet drawn at `drawn`.
    mutating func frame(_ drawn: CGFloat) {
        guard let settle else { return }
        travel = settle.to < settle.from ? min(travel, max(drawn, settle.to)) : max(travel, min(drawn, settle.to))
    }

    /// The system's spring is over: the travel is where the sheet settled, exactly.
    mutating func settled() {
        guard let settle else { return }
        travel = settle.to
        self.settle = nil
    }

    /// A travel not followed (the height's own layout): set as it is, any settle ended.
    mutating func set(_ next: CGFloat) {
        settle = nil
        travel = next
    }
}

/// Lays its content out again at every frame of an animated change of `travel` (decision
/// 65's timing, where the layout does not follow the sheet), so whatever is derived from the
/// progress (rooms, scales, opacities, paddings) follows one function of it all the way,
/// rather than each value going straight to its end (a row would then fade in before its room
/// had opened).
@Animatable
struct PlayerTravelReader<Content: View>: View {
    var travel: CGFloat
    let content: (CGFloat) -> Content

    init(travel: CGFloat, @ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.travel = travel
        self.content = content
    }

    var body: some View {
        content(PlayerCollapse.progress(travel: travel))
            // The fills crossfade with the sheet's opaque background, which comes in by
            // `travel` too.
            .environment(\.playerFillBlend, travel)
    }
}

/// Shows `fraction` of its content's height, the content laid out whole from the top (clip
/// it, or scale it to fit, to hide the rest); animatable, so a change of `fraction` slides
/// what is under it.
///
/// The content is measured and placed with one proposal, `contentProposal`: the width
/// offered and no height, so it lays out at its ideal height both times. Placed with the
/// height it measured (requests-12: the next chapter button missing), a `ViewThatFits` in it
/// could find its first choice a hair too tall for that height, as rounded (40.333333 points
/// asked of a row measured 40.333333 tall, at the xLarge and xxxLarge text sizes), and lay
/// out its fallback instead, cut short by the reveal: Previous Chapter showed and Next
/// Chapter, on the fallback's second line, did not.
@Animatable
struct RevealedHeight: Layout {
    var fraction: CGFloat

    /// What the content is offered, measured and placed alike.
    static func contentProposal(width: CGFloat?) -> ProposedViewSize {
        ProposedViewSize(width: width, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(Self.contentProposal(width: proposal.width))
        return CGSize(width: proposal.width ?? size.width, height: size.height * min(max(fraction, 0), 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        content.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading,
            proposal: Self.contentProposal(width: bounds.width))
    }
}
