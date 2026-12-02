import CoreGraphics
import CoreModel
import QuartzCore
import SwiftUI

/// How a reveal moves the text (decisions 58, 64, 69). Pure: the surfaces carry it out.
enum RevealPlan: Equatable {
    /// Nothing moves (already there, or a glide already heads to the sentence).
    case none
    /// `ReturnGlide`: every explicit reveal.
    case glide
    /// UIKit's animated scroll: read-along's short follows.
    case animated
    /// Set at once: read-along's long follows, and every move that cannot be animated.
    case atOnce

    /// The scrolling text.
    /// - Parameters:
    ///   - distance: from the text's offset to the sentence's follow offset (`room:
    ///     bottomRoom`); nil when the sentence is not laid out where the text is.
    ///   - glidingTo: the sentence a glide under way takes the text to.
    ///   - canAnimate: not Reduce Motion, the view in a window, its scene foreground-active.
    static func scroll(
        kind: Reveal, sentence: TextPosition, distance: CGFloat?, bandHeight: CGFloat, glidingTo: TextPosition?,
        canAnimate: Bool
    ) -> RevealPlan {
        // The second reveal of one Play: the glide under way goes on.
        if kind.isExplicit, glidingTo == sentence { return .none }
        if let distance, abs(distance) < 0.5 { return .none }
        guard canAnimate else { return .atOnce }
        if kind.isExplicit { return .glide }
        guard let distance, abs(distance) < 1.5 * bandHeight else { return .atOnce }
        return .animated
    }

    /// The pages: whether the turn to the sentence's page is animated. An explicit reveal
    /// plays one turn toward it whenever a page is shown (none: the book opening), a follow
    /// only to the page next to it. `canAnimate`: in a window, the scene foreground-active;
    /// Reduce Motion is not an input (the page-turn style draws its turns, the None style at
    /// once).
    static func pageTurnAnimated(kind: Reveal, isShowingPage: Bool, isNeighbor: Bool, canAnimate: Bool) -> Bool {
        canAnimate && ((kind.isExplicit && isShowingPage) || isNeighbor)
    }
}

/// Every explicit reveal's move in the scrolling text (requests-7 decision 58, decision 69:
/// Play, Read from Here, the headphones, Back to Listening Position): always
/// animated, in the same time however far the sentence is (`duration`, ease-in-out), so a far
/// one simply moves faster. The animation covers at most `reachScreens`: from farther (a long
/// way through the chapter, or from a chapter that is not laid out where the text is) the
/// text is first set `leadScreens` short of the sentence on the side it comes from, in the
/// direction of travel, and that last stretch is animated within the same time, so it reads
/// as one fast scroll and every frame has its text (the slices it shows are drawn as it is
/// set, `ReadingScrollView.tile`). Pure: offsets are the scroll view's content offset.
struct ReturnGlide: Equatable {
    /// Which way the text moves through the book: `down` toward its end (the sentence is
    /// after the place), `up` toward its start.
    enum Travel: Equatable {
        case down, up
    }

    /// The glide's time, whatever its distance: a short return's.
    static let duration: CFTimeInterval = 0.35
    /// The farthest a return animates all the way, in screens.
    static let reachScreens: CGFloat = 2
    /// How far short of the sentence a longer return sets the text, in screens: what it
    /// then animates.
    static let leadScreens: CGFloat = 1

    let from: CGFloat
    let to: CGFloat
    /// When it began (`CACurrentMediaTime`).
    let start: CFTimeInterval

    init(from: CGFloat, to: CGFloat, start: CFTimeInterval) {
        self.from = from
        self.to = to
        self.start = start
    }

    /// Where the glide to `target` begins, the text being at `current`: there while the
    /// target is within reach, else `leadScreens` short of it on the side it comes from.
    static func startOffset(from current: CGFloat, to target: CGFloat, screen: CGFloat) -> CGFloat {
        let distance = target - current
        guard abs(distance) > reachScreens * screen else { return current }
        return startOffset(to: target, travel: distance > 0 ? .down : .up, screen: screen)
    }

    /// Where the glide to `target` begins when the text comes from another chapter (one not
    /// laid out where the text was): `leadScreens` short of it on the side it comes from.
    static func startOffset(to target: CGFloat, travel: Travel, screen: CGFloat) -> CGFloat {
        let lead = leadScreens * screen
        return travel == .down ? target - lead : target + lead
    }

    /// The same, kept within the offsets the strip allows (`range`). When that side leaves
    /// less than a quarter of the lead (a chapter's first lines with nothing joined above
    /// them, as in Scroll), it begins on the other side instead, so the text still glides
    /// there rather than jumping.
    static func startOffset(
        to target: CGFloat, travel: Travel, screen: CGFloat, within range: ClosedRange<CGFloat>
    ) -> CGFloat {
        let start = min(max(startOffset(to: target, travel: travel, screen: screen), range.lowerBound), range.upperBound)
        guard abs(target - start) < leadScreens * screen / 4 else { return start }
        let other = startOffset(to: target, travel: travel == .down ? .up : .down, screen: screen)
        return min(max(other, range.lowerBound), range.upperBound)
    }

    /// The offset to show in the frame displayed at `time` (a display link's
    /// `targetTimestamp`): the start before it began, the target once it is over.
    func offset(at time: CFTimeInterval) -> CGFloat {
        guard !isFinished(at: time) else { return to }
        let progress = min(max((time - start) / Self.duration, 0), 1)
        return from + (to - from) * CGFloat(UnitCurve.easeInOut.value(at: progress))
    }

    /// The frame displayed at `time` shows the target (a microsecond's rounding of the
    /// frame times allowed).
    func isFinished(at time: CFTimeInterval) -> Bool {
        time - start >= Self.duration - 1e-6
    }
}
