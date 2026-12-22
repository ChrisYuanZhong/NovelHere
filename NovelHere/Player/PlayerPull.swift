import Observation
import SwiftUI

/// The reader bar's swipe up (decision 82, as the owner revised it after trying it): a drag
/// that leaves the bar's capsule mainly up pulls the player's panel out of the capsule under
/// the finger. No sheet moves while the finger is down: the capsule's glass becomes the panel
/// (`PlayerPullPanel`), its top under the finger, widening as the scrubber's track does and
/// pushing the chapter buttons off the screen while the capsule's icons fade out and the
/// compact player, laid out ahead of time, fades in inside it; past the compact height it
/// goes on toward the large one, the player's layout opening with it (decision 76). Back down
/// to the bar it closes into the capsule again, the same way backwards. Let go, it settles
/// where the finger's place and speed point (`Target`): back into the capsule, at the compact
/// height or at the large one; at either height the real sheet then takes its place,
/// presented with no animation exactly where the panel came to rest. Between compact and
/// large the panel turns into the large sheet's own shape as it rises (`fullness`), so a
/// finger at the top holds the large sheet itself and letting go there moves nothing.
///
/// A tap on the bar's headphones or on the home screen's mini player plays the same
/// expansion out of it, with no finger (`expand`); the sheet closing plays it backward
/// (`collapse`), and a drag of the open sheet hands the sheet to the panel under the finger.
///
/// The source's gesture writes the finger here (`top`); the panel and the source draw from
/// it; `PlayerSheetHandOff` settles it and hands it to the sheet and back.
@Observable
@MainActor
final class PlayerPull {
    /// The panel's drawn top on screen while a pull shows (window points); nil otherwise.
    /// A release animates it to where the pull settles.
    var top: CGFloat?
    /// How far below its place at `top` the whole panel is drawn: a sheet swiped down is its
    /// height's shape moved down, and a close's panel starts there, the drop going to none
    /// as the panel goes into the source (`collapse`). None otherwise.
    var drop: CGFloat = 0
    /// The pull's shapes, fixed as it begins; nil with no pull.
    private(set) var geometry: PlayerPullGeometry?
    /// The pull's shapes with the real sheet's, once it was found, hidden under the panel at
    /// rest, to be drawn otherwise than the panel (`PlayerPullGeometry.meeting`); and how far
    /// the panel has gone from its own to them (0 to 1, animated).
    private(set) var meeting: PlayerPullGeometry?
    private(set) var met: CGFloat = 0
    /// Where the finger let the pull go (nil while it is down or with no pull).
    private(set) var settling: Target?
    /// A finger is pulling now: changed only as a pull begins and ends, so what reads it is
    /// not drawn again at every move.
    private(set) var isDragging = false
    /// Counts the pulls shown, so a time limit set for one never ends the next.
    @ObservationIgnored private var generation = 0

    /// Where a pull let go settles.
    enum Target: Equatable {
        /// Back into the source (the bar's capsule, the mini player).
        case dismiss
        case compact, large
    }

    var isActive: Bool { geometry != nil }

    /// This pull, for what runs later to tell it from a later one (`isCurrent`): every
    /// `begin`, `expand`, `collapse` and `end` makes a new one.
    var token: Int { generation }

    func isCurrent(_ token: Int) -> Bool {
        generation == token
    }

    func begin(_ geometry: PlayerPullGeometry, top: CGFloat) {
        generation += 1
        self.geometry = geometry
        forgetMeeting()
        drop = 0
        settling = nil
        isDragging = true
        self.top = geometry.clampedTop(top)
    }

    /// A tap's expansion: the panel stands where the source is, on its way to `target`'s
    /// top, which the caller animates it to (`top(for:)`). Touches stop at it meanwhile.
    func expand(_ geometry: PlayerPullGeometry, to target: Target) {
        generation += 1
        self.geometry = geometry
        forgetMeeting()
        drop = 0
        settling = target
        isDragging = false
        top = geometry.capsule.minY
    }

    /// The sheet closing (its close button, a swipe down): the panel stands where the sheet
    /// is drawn, `top`, on its way back into the source, which the caller animates it to
    /// (`top(for: .dismiss)`); the sheet goes hidden as the panel shows (`PlayerSheetReveal`).
    /// Touches stop at it meanwhile.
    func collapse(_ geometry: PlayerPullGeometry, from top: CGFloat, drop: CGFloat = 0) {
        generation += 1
        self.geometry = geometry
        forgetMeeting()
        settling = .dismiss
        isDragging = false
        self.top = geometry.clampedTop(top)
        self.drop = max(drop, 0)
    }

    /// The panel, at rest at a height, goes to the shape of the real sheet hidden under it
    /// (`shapes`), which then takes its place: asked in the animation it goes in.
    func meet(_ shapes: PlayerPullGeometry) {
        guard isActive, let settling, settling != .dismiss else { return }
        meeting = shapes
        met = 1
        top = shapes.top(for: settling)
    }

    private func forgetMeeting() {
        meeting = nil
        met = 0
    }

    func move(to top: CGFloat) {
        guard isDragging, let geometry else { return }
        self.top = geometry.clampedTop(top)
    }

    /// The finger lifted moving `velocity` points a second (positive down): where the pull
    /// settles, and the panel's top there (nil with no pull).
    /// A release that may not close (`closes` false: a touch the system canceled) settles
    /// at compact where it would have closed.
    func release(velocity: CGFloat, closes: Bool = true) -> (target: Target, top: CGFloat)? {
        guard isDragging, let geometry, let top else { return nil }
        isDragging = false
        var target = geometry.target(top: top, velocity: velocity)
        if !closes, target == .dismiss { target = .compact }
        settling = target
        return (target, geometry.top(for: target))
    }

    /// The pull is over: the bar is itself again, or the sheet has taken the panel's place.
    func end() {
        generation += 1
        top = nil
        drop = 0
        geometry = nil
        forgetMeeting()
        settling = nil
        isDragging = false
    }

    /// The panel waits now (on the system: a sheet presented, dismissed or moved under it; or
    /// on the book opening for listening): if this pull still shows `limit` later, `recover`
    /// runs, to end it, unless the returned task is canceled first (the wait is over). Each
    /// hand-off counts on a step the system owes (a presentation, a dismissal, a frame report,
    /// a completion that finds the state it left); one that never came would leave the panel
    /// over the page, a picture taking its touches, and the sheet hidden under it, with
    /// nothing to end them.
    @discardableResult
    func limitHandOff(to limit: Duration = handOffLimit, recover: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        let pull = generation
        return Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, generation == pull, isActive else { return }
            recover()
        }
    }

    /// Longer than any hand-off takes: the panel's way (half a second at most), the sheet's
    /// waits under it (`PlayerSheetReveal.settleLimit` each: one, or over the reader after a
    /// drag let go at a height two, the sheet's move and then its report's, should it still be
    /// moving at the first; a dismissal the presenter began meanwhile ends within one), its way
    /// to the sheet's own shape (`meet`, the panel's settle) and a few frames.
    nonisolated static let handOffLimit: Duration = .seconds(3)

    /// How far ahead a release's speed carries it, in seconds: chosen by feel, as no API gives
    /// the system sheet's own projection (a scroll view's normal deceleration would carry it
    /// about half a second).
    nonisolated static let projection: CGFloat = 0.2
    /// Below this share of the compact height (projected), the pull closes into the capsule.
    nonisolated static let dismissShare: CGFloat = 0.5

    /// Where a pull let go at `height` (a layout height, compact's units), moving `velocity`
    /// layout points a second (positive down), settles. Pure.
    nonisolated static func target(height: CGFloat, velocity: CGFloat, compact: CGFloat, large: CGFloat?) -> Target {
        let projected = height - velocity * projection
        if projected < compact * dismissShare { return .dismiss }
        if let large, large > compact, projected > (compact + large) / 2 { return .large }
        return .compact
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

/// What decides, outside the presenter's state, whether the player closes back into its
/// source: the presenter hands the sheet's swipe down a new closure as it changes, so the
/// closure never reads these as they were.
struct PlayerCloseEnvironment: Equatable {
    var reduceMotion: Bool
    var horizontalSizeClass: UserInterfaceSizeClass?
    var verticalSizeClass: UserInterfaceSizeClass?
    var dynamicTypeSize: DynamicTypeSize
    var isVoiceOverOn = false
    /// The appearance the panel's dimming is matched to (over the tab view).
    var dimmingAppearance: SheetDimming.Appearance?
}

/// Where a tap's expansion (or a pull) comes out of: the bar's capsule as it stands, with its
/// symbols, leading to trailing, and each one's width; or the home screen's mini player, with
/// none (its own content fades out under the panel).
struct PlayerPullSource: Equatable {
    var frame: CGRect
    enum Symbol: Equatable {
        case system(String)
        case autoTurn(running: Bool)
    }

    var symbols: [Symbol] = []
    var itemWidth: CGFloat = 0
}
