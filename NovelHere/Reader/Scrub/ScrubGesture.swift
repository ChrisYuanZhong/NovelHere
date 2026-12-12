import CoreGraphics
import Foundation

/// The capsule's touch, from touch-down to lift, as a pure reducer (requests-4 decision 28):
/// what turns the bottom bar's capsule into the chapter scrubber, and what stays a tap.
///
/// - A lift before anything else is a tap: the capsule's buttons act as they always did.
/// - A press held `holdDuration` (100 ms) opens the scrubber where the finger is. Travel
///   under the slop before that is jitter and is dropped, so a still hold never moves the
///   text (following the voice stays on).
/// - A drag that passes the slop first, mainly sideways, opens it at once, and the same drag
///   goes on scrubbing: the scrubber starts at the touch-down x and moves to where the
///   finger is, so the travel since the touch went down counts.
/// - A drag that passes the slop first, mainly up, pulls the player's panel out of the
///   capsule (decision 82, `PlayerPull`, `PlayerPullPanel`): its top follows the finger
///   (`pullBegin`, `pullMove`) until the lift lets it go (`pullEnd`), and the reader presents
///   the sheet where the panel settles. It never scrubs. A slow start the
///   hold opened the scrubber for, the finger not yet past the slop, still pulls when it
///   leaves mainly up: the scrubber closes where it opened (`end`) and the pull begins.
/// - A drag that passes the slop first, mainly down, gives the touch up: it never scrubs,
///   and the buttons treat it as they always did.
/// - A firm tap is still a tap: a lift within `tapGrace` (250 ms) of the touch-down, the
///   finger never past the slop, after the hold opened the scrubber, closes it and taps the
///   button where the touch went down (`tap`), which the track took the press from.
///
/// The bar runs the clock (`startHoldTimer`), opens the scrubber (`begin`), tracks the finger
/// (`move`) and closes it on the lift or a cancellation (`end`). Once `begin` has come, the
/// buttons' taps are swallowed until the lift (the bar's `didHold`).
struct ScrubGesture: Equatable {
    enum Phase: Equatable {
        /// No finger on the capsule.
        case idle
        /// Down, neither a hold nor a drag yet: a lift now is the buttons' tap.
        case pressing
        /// The scrubber was asked to open; the finger drives it until the lift.
        case scrubbing
        /// The finger left mainly up first: it pulls the player's panel up until the lift.
        case pulling
        /// The finger left mainly down first: the touch is the buttons' alone.
        case declined
    }

    enum Action: Equatable {
        /// The touch went down: run the hold's clock, then call `holdElapsed(touch:)`.
        case startHoldTimer(touch: Int)
        /// Open the scrubber with the finger at `x` (the transition and its haptic, H1).
        case begin(atX: CGFloat)
        /// The finger is at `x` (screen coordinates) while scrubbing.
        case move(toX: CGFloat)
        /// The finger lifted, or the system canceled the touch, while scrubbing.
        case end
        /// After `end`: the touch was a tap on the button under `x`, where it went down.
        case tap(atX: CGFloat)
        /// Begin the pull: the player's panel comes out of the capsule, its top following the
        /// finger `dy` points below where the touch went down (negative: above it).
        case pullBegin(dy: CGFloat)
        /// The finger is `dy` points below where the touch went down while pulling.
        case pullMove(dy: CGFloat)
        /// The finger lifted while pulling (`lifted`), or the system canceled the touch: the
        /// panel settles at a height, where the sheet takes its place, or goes back into the
        /// capsule.
        case pullEnd(lifted: Bool)
    }

    /// How long a still press takes to open the scrubber (the owner's 100 ms, which was
    /// UIKit's half-second long press).
    static let holdDuration = Duration.milliseconds(100)
    /// How far the finger travels before a drag is told from a press: SwiftUI's default
    /// `DragGesture` minimum distance, also UIKit's long-press allowable movement.
    static let slop: CGFloat = 10
    /// A lift this soon after the touch-down, with no travel, is a tap even though the hold
    /// opened the scrubber: many taps last 100 ms or more (requests-4 decision 28: "Tapping
    /// one of the buttons is the same as before").
    static let tapGrace: TimeInterval = 0.25

    private(set) var phase = Phase.idle
    /// Counts touches, so a clock left over from an earlier touch does nothing.
    private(set) var touch = 0
    /// Where this touch went down, and where the finger is now (screen coordinates).
    private(set) var start = CGPoint.zero
    private(set) var location = CGPoint.zero
    /// When this touch went down (seconds, the drag events' clock).
    private(set) var downTime: TimeInterval = 0
    /// The scrubber opened by the hold, not by a drag.
    private(set) var openedByHold = false
    /// The finger went past the slop from the touch-down at some point.
    private(set) var hasTraveled = false

    /// The finger is on the capsule at `location`, having gone down at `start` (a drag
    /// event; the first one comes at touch-down, at `time` seconds).
    mutating func changed(to location: CGPoint, from start: CGPoint, at time: TimeInterval = 0) -> [Action] {
        switch phase {
        case .idle:
            touch += 1
            phase = .pressing
            self.start = start
            self.location = location
            downTime = time
            openedByHold = false
            hasTraveled = false
            return [.startHoldTimer(touch: touch)] + classify()
        case .pressing:
            self.location = location
            return classify()
        case .scrubbing:
            guard location != self.location else { return [] }
            self.location = location
            if openedByHold, !hasTraveled, distance(from: start, to: location) >= Self.slop,
               location.y - start.y < 0, abs(location.y - start.y) > abs(location.x - start.x) {
                phase = .pulling
                hasTraveled = true
                return [.end, .pullBegin(dy: location.y - start.y)]
            }
            if distance(from: self.start, to: location) >= Self.slop { hasTraveled = true }
            return [.move(toX: location.x)]
        case .pulling:
            guard location != self.location else { return [] }
            self.location = location
            return [.pullMove(dy: location.y - start.y)]
        case .declined:
            return []
        }
    }

    /// The hold's clock for `touch` ran out: a press still undecided opens the scrubber
    /// where the finger is now.
    mutating func holdElapsed(touch: Int) -> [Action] {
        guard touch == self.touch, phase == .pressing else { return [] }
        phase = .scrubbing
        openedByHold = true
        return [.begin(atX: location.x)]
    }

    /// The finger lifted at `time` seconds, or the touch was canceled (`time` nil: never a
    /// tap). Idempotent.
    mutating func ended(at time: TimeInterval? = nil) -> [Action] {
        let ending = phase
        phase = .idle
        if ending == .pulling { return [.pullEnd(lifted: time != nil)] }
        guard ending == .scrubbing else { return [] }
        if openedByHold, !hasTraveled, let time, time - downTime <= Self.tapGrace {
            return [.end, .tap(atX: start.x)]
        }
        return [.end]
    }

    /// Past the slop, mainly sideways: the scrubber opens at the touch-down x and moves to
    /// the finger at once. Past it mainly up: the player's pull begins where the finger is.
    /// Mainly down: declined. Within it: nothing yet.
    private mutating func classify() -> [Action] {
        let dx = location.x - start.x
        let dy = location.y - start.y
        guard distance(from: start, to: location) >= Self.slop else { return [] }
        hasTraveled = true
        guard abs(dx) > abs(dy) else {
            guard dy < 0 else {
                phase = .declined
                return []
            }
            phase = .pulling
            return [.pullBegin(dy: dy)]
        }
        phase = .scrubbing
        return [.begin(atX: start.x), .move(toX: location.x)]
    }

    private func distance(from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        return (dx * dx + dy * dy).squareRoot()
    }
}
