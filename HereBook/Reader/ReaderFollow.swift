import Foundation
import UIKit

/// Auto-follow (requests-6 decision 48): when playback moves on to the next sentence, the
/// text moves to keep it in view only if the sentence highlighted until then is on screen
/// (any part of it, in the `ReadableBand`, decision 54) and the reading surface has been
/// left alone for a second: no finger on
/// it, no sentence menu or scrub holding it, and nothing the user did to it (a lift, a drag,
/// a turn, the end of a fling) in the last `quietSeconds`. Otherwise that transition leaves
/// the text where it is: nothing is owed, and the next transition asks again. Play, Read
/// from Here and Back to Listening Position move the text whatever this says.
enum AutoFollow {
    /// How the text moves as the listening sentence changes.
    enum Move: Equatable {
        /// Playback started, from any control: the sentence comes into view whatever the
        /// user is doing (requests-5 decision 39; an explicit reveal).
        case reveal
        /// Playback moved on, and auto-follow allows it (`follows`).
        case follow
    }

    /// How long the surface must be left alone before a transition may move the text.
    static let quietSeconds: CFTimeInterval = 1

    /// What the text does as the listening sentence changes from `previous` to `mark`: comes
    /// into view when playback starts; follows a sentence read aloud after another when
    /// `follows` allows it; else stays (a pause, a paused sentence moving, a refused
    /// transition). `previousOnScreen`: some of `previous` is on screen now.
    static func move(
        from previous: ListeningMark?, to mark: ListeningMark, previousOnScreen: Bool, menuIsUp: Bool, touch: SurfaceTouch,
        now: CFTimeInterval
    ) -> Move? {
        if previous?.isActive != true, mark.isActive { return .reveal }
        guard mark.isActive, let previous, previous != mark,
            follows(previousOnScreen: previousOnScreen, menuIsUp: menuIsUp, touch: touch, now: now)
        else { return nil }
        return .follow
    }

    /// Whether a transition moves the text. `previousOnScreen`: some of the sentence
    /// highlighted until now is on screen; `menuIsUp`: the sentence menu is up over the text.
    static func follows(previousOnScreen: Bool, menuIsUp: Bool, touch: SurfaceTouch, now: CFTimeInterval) -> Bool {
        previousOnScreen && !menuIsUp && touch.isQuiet(at: now)
    }
}

/// The user's hands on the reading surface, for auto-follow (decision 48): the fingers down
/// on it now (`SurfaceTouchRecognizer`), the holds that keep it still without a finger on
/// it (a scrub from the bottom bar), and when the user last touched or moved it. Times are
/// `CACurrentMediaTime()` seconds, the timebase of `UITouch.timestamp`.
struct SurfaceTouch: Equatable {
    private(set) var fingersDown = 0
    private(set) var holds = 0
    /// The last finger down or up, move of the user's, or hold's start or end.
    private(set) var lastActivity: CFTimeInterval = -.infinity

    /// Fingers came down on the surface.
    mutating func began(count: Int, at time: CFTimeInterval) {
        fingersDown += max(count, 0)
        noteActivity(at: time)
    }

    /// Fingers lifted, or the system took them (canceled); never below none.
    mutating func ended(count: Int, at time: CFTimeInterval) {
        fingersDown = max(fingersDown - max(count, 0), 0)
        noteActivity(at: time)
    }

    /// The user moved the text, or something of theirs on it came to an end (a fling's
    /// momentum, a finger's page turn, a jump from the contents): it counts as a touch now.
    mutating func noteActivity(at time: CFTimeInterval) {
        lastActivity = max(lastActivity, time)
    }

    /// Something holds the text still without a finger on the surface (a scrub).
    mutating func beginHold(at time: CFTimeInterval) {
        holds += 1
        noteActivity(at: time)
    }

    /// A hold let go: the surface counts as touched now.
    mutating func endHold(at time: CFTimeInterval) {
        holds = max(holds - 1, 0)
        noteActivity(at: time)
    }

    /// The surface was replaced (another page turn): fingers on the old one no longer count.
    mutating func surfaceChanged() {
        fingersDown = 0
    }

    /// Nothing is on the surface or holding it, and nothing touched it for `quietSeconds`.
    func isQuiet(at now: CFTimeInterval) -> Bool {
        fingersDown == 0 && holds == 0 && now - lastActivity >= AutoFollow.quietSeconds
    }
}

/// Where text counts as on screen for 回到朗读位置 and auto-follow (requests-6 decision 54),
/// in the surface view's y (the whole screen): inside the safe area, so not under the Dynamic
/// Island or the status bar's place nor over the home indicator; with the bars shown, below
/// the top bar too (the surface view's own safe area leaves it out) and above the bottom
/// bar (`ReaderChrome.bottomBarInset`: it floats over the surface and leaves its safe area
/// alone). A line only outside it is off screen.
enum ReadableBand {
    static func of(height: CGFloat, viewInsets: UIEdgeInsets, windowInsets: UIEdgeInsets, bottomBarInset: CGFloat)
        -> Range<CGFloat>
    {
        let top = max(viewInsets.top, windowInsets.top)
        let bottom = height - max(viewInsets.bottom, windowInsets.bottom, bottomBarInset)
        return top..<max(top, bottom)
    }
}
