import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// The reader bar's swipe up (decision 79): a drag that leaves the bar's capsule mainly up
/// presents the full player at once, with no animation of its own, and its top follows the
/// finger: it starts at the bar's top edge, so the bar turns into the player, and moves as
/// far as the finger does, from the bar's top to the large height (the compact column's
/// layout and decision 76's expand follow its height as they follow any drag of the sheet).
/// Let go, it settles where the finger's travel and speed point (`PlayerPull.target`):
/// compact, large, or away below half the compact height.
///
/// The reader writes the finger here; the player reads it, sizes its sheet to put its top
/// there and settles it on the lift.
@Observable
@MainActor
final class PlayerPull {
    enum State: Equatable {
        /// The finger is on the bar: the sheet's top goes to `top` (window points).
        case dragging(top: CGFloat)
        /// The finger lifted at `top`, moving `velocity` points a second (positive down); or
        /// the system canceled the touch (`velocity` 0).
        case released(top: CGFloat, velocity: CGFloat)

        var top: CGFloat {
            switch self {
            case .dragging(let top), .released(let top, _): top
            }
        }
    }

    /// Nil while no pull is under way, or once the player took the last one's release.
    var state: State? {
        didSet {
            let dragging = if case .dragging = state { true } else { false }
            if dragging != isDragging { isDragging = dragging }
        }
    }
    /// Where the player sent the last pull it let go (nil while a pull is under way): the
    /// reader brings the listening sentence above a player that stays.
    var letGo: Target?

    /// A finger is pulling now: changed only as a pull begins and ends, so the reader page,
    /// which reads it, is not drawn again at every move.
    private(set) var isDragging = false

    /// The shortest the sheet is made while the finger pulls it.
    nonisolated static let minimumHeight: CGFloat = 24

    /// Where a pull let go at `height` (the sheet's layout height), moving `velocity`
    /// points a second (positive down, in the sheet's layout points), settles. Pure.
    enum Target: Equatable {
        case dismiss, compact, large
    }

    /// How far ahead a release's speed carries it, in seconds: the system sheet's own
    /// projection is close to a scroll view's normal deceleration over about this long.
    nonisolated static let projection: CGFloat = 0.2
    /// Below this share of the compact height (projected), the player goes.
    nonisolated static let dismissShare: CGFloat = 0.5

    nonisolated static func target(height: CGFloat, velocity: CGFloat, compact: CGFloat, large: CGFloat?) -> Target {
        let projected = height - velocity * projection
        if projected < compact * dismissShare { return .dismiss }
        if let large, large > compact, projected > (compact + large) / 2 { return .large }
        return .compact
    }

    /// The layout height that puts the sheet's top at `top` on screen, from a sheet last
    /// reported `reportedHeight` tall in layout with its drawn top at `reportedTop`, kept
    /// between `minimum` and `maximum`. Pure.
    ///
    /// The sheet's top moves a point per point of height: the floating sheet is drawn a
    /// little smaller than its layout (0.96 on the iPhone 18 Pro simulator, iOS 27.2), and
    /// smaller still while it is short (0.86 at 61 points), so its top moves a little less than
    /// its height, and a step by the drawn share overshot the finger by up to 60 points as the
    /// share grew under 130 points; a step by the whole height falls short by 4% of the
    /// finger's move between two reports, a fraction of a point, made up by the next.
    nonisolated static func height(
        forTop top: CGFloat, reportedHeight: CGFloat, reportedTop: CGFloat, minimum: CGFloat, maximum: CGFloat
    ) -> CGFloat {
        min(max(reportedHeight + reportedTop - top, minimum), max(maximum, minimum))
    }
}

/// The finger's speed at the lift (points a second, positive down), from where it was a
/// tenth of a second before: a finger that stopped before lifting lets go still. (The drag
/// gesture's own `velocity` kept the last move's speed after the finger had stopped for
/// 600 ms, seen in the simulator.) Pure.
struct PullVelocity: Equatable {
    struct Sample: Equatable {
        var y: CGFloat
        var time: TimeInterval
    }

    nonisolated static let window: TimeInterval = 0.1

    private(set) var samples: [Sample] = []

    /// A move of the finger to `y` at `time` (seconds).
    mutating func add(y: CGFloat, at time: TimeInterval) {
        samples.append(Sample(y: y, time: time))
        samples.removeAll { time - $0.time > Self.window }
    }

    /// The speed of a lift at `y` at `time`: from the oldest move within the window before
    /// it; 0 with none.
    func velocity(liftedAt y: CGFloat, time: TimeInterval) -> CGFloat {
        guard let first = samples.first(where: { time - $0.time <= Self.window }), time > first.time else { return 0 }
        return (y - first.y) / CGFloat(time - first.time)
    }
}

/// The sheet's height while the reader bar's pull holds it (decision 79): one detent whose
/// height moves with the finger, so the sheet keeps the same selected detent all the way and
/// only its height is resolved again (`PlayerSheetMotion.invalidateDetents`); a new
/// `.height` detent at each move made the system put the sheet back at another of its heights
/// for a frame and animate it to the new one (seen in the simulator, iOS 27.2).
struct PlayerPullDetent: CustomPresentationDetent {
    /// The layout height asked for now; one player sheet is up at a time.
    nonisolated(unsafe) static var height: CGFloat = PlayerPull.minimumHeight

    static func height(in context: Context) -> CGFloat? {
        min(height, context.maxDetentValue)
    }
}
