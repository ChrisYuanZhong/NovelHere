import CoreGraphics

/// Read-along (requests-10, decision 64): where the listening sentence is, for following.
enum FollowSpot: Equatable {
    /// Not laid out where the text is shown (a chapter not in the strip, another page).
    case away
    /// Pages: the page shown holds the sentence's start.
    case onPage
    /// Scrolling: its first line's top, and the follow band then, in the view's y.
    case line(top: CGFloat, band: Range<CGFloat>)

    /// The voice reached what is shown: the page shown holds the sentence's start, or its
    /// first line is at or above the follow line (and not above the band).
    var isCaughtUp: Bool {
        switch self {
        case .away: false
        case .onPage: true
        case .line(let top, let band): FollowLine.isAtOrAboveLine(top: top, of: band)
        }
    }
}

/// The read-along line and its zones (decision 64), in screen points of the follow band: the
/// readable band (`ReadableBand`), which ends at the reader's player sheet while that covers
/// part of the text. Following puts a sentence's first line on the line, a fifth of the way
/// down the band; a sentence between the band's top and the line is never pulled down, and
/// one too tall to fit below the line is raised until it ends `margin` above the band's
/// bottom, never higher than `margin` below its top.
enum FollowLine {
    /// The line's place down the band.
    static let share: CGFloat = 0.2
    /// A rest with the sentence's first line in this top share of the band follows again.
    static let zoneShare: CGFloat = 1.0 / 3
    /// The step style moves only once the first line is past this share of the band.
    static let stepShare: CGFloat = 0.6
    /// A first line this far below its target still counts as in place.
    static let slack: CGFloat = 8
    /// What a raised sentence keeps clear of the band's ends.
    static let margin: CGFloat = 12
    /// A user's move that carried the sentence this far down the screen is a move back.
    static let directionSlack: CGFloat = 4
    /// A first line this close above the band's top still counts as inside it.
    static let edgeSlack: CGFloat = 0.5

    enum Style: Equatable {
        /// Every sentence that starts below its target moves (lyrics style): the default, and
        /// every explicit reveal.
        case continuous
        /// Only a sentence past `stepShare` of the band, or running off its bottom, moves:
        /// following under Reduce Motion or VoiceOver.
        case step
    }

    /// Where a followed sentence's first line goes, unless it is too tall (`target`).
    static func line(in band: Range<CGFloat>) -> CGFloat {
        band.lowerBound + share * height(of: band)
    }

    /// Where a move puts the first line's top: on the line, raised for a sentence that would
    /// run past the band's bottom from there until it ends `margin` above it, never above
    /// `margin` below the band's top (a sentence taller than the band starts there).
    static func target(in band: Range<CGFloat>, sentenceHeight: CGFloat) -> CGFloat {
        max(band.lowerBound + margin, min(line(in: band), band.upperBound - margin - sentenceHeight))
    }

    /// Whether a sentence whose first line's top is `top` and last line's bottom `bottom`
    /// moves: it starts above the band, or (`continuous`) below its target, or (`step`) past
    /// `stepShare` of the band or off its bottom and below its target.
    static func needsMove(top: CGFloat, bottom: CGFloat, in band: Range<CGFloat>, style: Style) -> Bool {
        if top < band.lowerBound - edgeSlack { return true }
        let target = target(in: band, sentenceHeight: bottom - top)
        switch style {
        case .continuous:
            return top > target + slack
        case .step:
            return top > band.lowerBound + stepShare * height(of: band) || (bottom > band.upperBound && top > target + slack)
        }
    }

    /// The first line's top is in the band's upper third: a rest there follows again.
    static func isInUpperThird(top: CGFloat, of band: Range<CGFloat>) -> Bool {
        top >= band.lowerBound - edgeSlack && top <= band.lowerBound + zoneShare * height(of: band)
    }

    /// The first line's top is between the band's top and the line (within `slack`): the
    /// voice caught up with what is shown.
    static func isAtOrAboveLine(top: CGFloat, of band: Range<CGFloat>) -> Bool {
        top >= band.lowerBound - edgeSlack && top <= line(in: band) + slack
    }

    private static func height(of band: Range<CGFloat>) -> CGFloat {
        band.upperBound - band.lowerBound
    }
}

/// Whether the reader's text follows the voice (requests-10, decision 64). While it follows,
/// every change of the listening sentence moves the text as `FollowLine` says, unless held
/// (a finger, the menu, a scrub, the second after a touch: that change is let go, nothing
/// owed). The user's own move detaches it; Play, Read from Here, Back to Listening Position,
/// the reader's headphones and the book opening at the sentence follow again (`engage`), and
/// so do a rest of the user's move with the sentence in the band's upper third (not one that
/// carried it down the screen: a move back to re-read) and the voice catching up with what
/// is shown once the text is at rest.
struct ReadAlong: Equatable {
    enum Mode: Equatable {
        case following
        case detached
    }

    /// Detached until the text first follows: the book opening at the listening sentence
    /// engages through its reveal, one opened at its reading position at its first rest with
    /// the sentence in the upper third.
    private(set) var mode = Mode.detached
    /// Where the sentence was when the user's latest move began (detached only).
    private(set) var moveStart: FollowSpot?
    /// A move of the user's is under way, from its start until the text comes to rest
    /// (detached only). The voice does not catch up meanwhile: where the sentence is
    /// mid-drag, mid-fling, mid-turn or while a jump's chapter loads is not where the move
    /// leaves it, and following then would pull the text back from where the user takes it
    /// (a read-ahead past the highlight). The rest decides (`rested`).
    private(set) var isUserMoving = false

    /// An explicit reveal: the text follows from now on.
    mutating func engage() {
        mode = .following
        moveStart = nil
        isUserMoving = false
    }

    /// The user moved the text (a drag or fling, a page turn, the status bar's tap, a scrub
    /// that moved, VoiceOver's scroll or Position in Chapter, a jump, a chapter button):
    /// detached, the sentence's spot as the move began kept, until the move's rest.
    mutating func userMoved(from spot: FollowSpot) {
        mode = .detached
        moveStart = spot
        isUserMoving = true
    }

    /// The text came to rest while detached: the user's move, if any, is over; following
    /// again when the page shown holds the sentence's start, or its first line is in the
    /// band's upper third, unless the user's latest move carried it down the screen from
    /// where it was visible. True when it follows again.
    @discardableResult
    mutating func rested(at spot: FollowSpot) -> Bool {
        guard mode == .detached else { return false }
        isUserMoving = false
        switch spot {
        case .away:
            return false
        case .onPage:
            engage()
            return true
        case .line(let top, let band):
            guard FollowLine.isInUpperThird(top: top, of: band) else { return false }
            if case .line(let start, let startBand)? = moveStart, start >= startBand.lowerBound - FollowLine.edgeSlack,
                top > start + FollowLine.directionSlack
            {
                return false
            }
            engage()
            return true
        }
    }

    /// The listening sentence changed from `previous` to `mark`: playback starting (from
    /// any control) reveals it and follows; another sentence, read aloud or moved while
    /// paused, is followed while following and not held, and while detached only once the
    /// voice caught up with what is shown (`spot`, the new sentence's) with the text at rest
    /// (not during the user's move, `isUserMoving`), which follows again. Pausing, resuming
    /// the same sentence's mark and nil → paused move nothing.
    mutating func sentenceChanged(
        from previous: ListeningMark?, to mark: ListeningMark, spot: FollowSpot, isHeld: Bool
    ) -> AutoFollow.Move? {
        if previous?.isActive != true, mark.isActive {
            engage()
            return .reveal
        }
        guard let previous, previous.chapterIndex != mark.chapterIndex || previous.utf16Range != mark.utf16Range else {
            return nil
        }
        if mode == .detached {
            guard !isUserMoving, spot.isCaughtUp else { return nil }
            engage()
        }
        return isHeld ? nil : .follow
    }
}

/// The reader's headphones (requests-10): whether opening the player brings the listening
/// sentence above it. While this book is open for listening and heard, always (the owner's
/// words, however far the listener scrolled); paused, only a sentence partly on screen (the
/// listener may be reading elsewhere; Play reveals anyway); another book's player, never.
enum PlayerReveal {
    static func wanted(isOpenHere: Bool, isAudible: Bool, isOnScreen: Bool) -> Bool {
        isOpenHere && (isAudible || isOnScreen)
    }
}

/// When the headphones' reveal is made (requests-10): armed as the headphones open the
/// player, made once the sheet's frame has stayed the same for `settle`, or after `fallback`
/// with no frame reported at all, whichever comes first; the sheet going, or the user moving
/// the text first, drops it. The model runs the one wait this asks for
/// (`ReaderModel+PlayerSheet`). These waits are the design's, not retries.
struct PlayerRevealTiming: Equatable {
    /// What the model does with its wait.
    enum Step: Equatable {
        /// Start the wait again, for this long, in place of any: the reveal is made when it
        /// runs out (`fire`).
        case wait(Duration)
        /// Stop the wait: the reveal is not made.
        case cancel
        /// Leave the wait as it is.
        case keep
    }

    /// The sheet's frame unchanged this long counts as settled.
    static let settle = Duration.milliseconds(150)
    /// With no frame reported this long after the headphones, the reveal is made anyway.
    static let fallback = Duration.milliseconds(600)

    /// The headphones asked for the reveal, and it has not been made or dropped yet.
    private(set) var isArmed = false

    /// The headphones open the player and want the sentence above it (`PlayerReveal`).
    mutating func arm() -> Step {
        isArmed = true
        return .wait(Self.fallback)
    }

    /// The sheet reported `frame`, `previous` being the frame reported before (nil: none
    /// yet); a nil `frame`: the sheet went, also before reporting any frame.
    mutating func sheetReported(_ frame: CGRect?, previous: CGRect?) -> Step {
        guard frame != nil else { return disarm() }
        guard isArmed, frame != previous else { return .keep }
        return .wait(Self.settle)
    }

    /// The reveal is not made (the sheet went, or the user moved the text first).
    mutating func disarm() -> Step {
        isArmed = false
        return .cancel
    }

    /// The wait ran out: true once, when the reveal is made now.
    mutating func fire() -> Bool {
        defer { isArmed = false }
        return isArmed
    }
}
