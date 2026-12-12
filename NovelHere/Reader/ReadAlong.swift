import CoreGraphics

/// The read-along line (decision 64), in screen points of the follow band: the
/// readable band (`ReadableBand`), which ends at the reader's player sheet while that covers
/// part of the text. Following puts a sentence's first line on the line, a fifth of the way
/// down the band; a sentence between the band's top and the line is never pulled down, and
/// one too tall to fit below the line is raised until it ends `margin` above the band's
/// bottom, never higher than `margin` below its top.
enum FollowLine {
    /// The line's place down the band.
    static let share: CGFloat = 0.2
    /// The step style moves only once the first line is past this share of the band.
    static let stepShare: CGFloat = 0.6
    /// A first line this far below its target still counts as in place.
    static let slack: CGFloat = 8
    /// What a raised sentence keeps clear of the band's ends.
    static let margin: CGFloat = 12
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

    /// A first line whose top is `top` starts inside the band (requests-11 decision 73: the
    /// voice reached what is shown): not above its top, beyond `edgeSlack`, nor at or below
    /// its bottom.
    static func startsInside(top: CGFloat, of band: Range<CGFloat>) -> Bool {
        top >= band.lowerBound - edgeSlack && top < band.upperBound
    }

    private static func height(of band: Range<CGFloat>) -> CGFloat {
        band.upperBound - band.lowerBound
    }
}

/// Whether the reader's text follows the voice (requests-10 decision 64, requests-11 decision
/// 73). While it follows, every change of the listening sentence moves the text as
/// `FollowLine` says, unless held (a finger, the menu, a scrub, the second after a touch: that
/// change is let go, nothing owed). The user's own move detaches it while the move lasts
/// (`isUserMoving`: nothing follows mid-drag, mid-fling, mid-turn or while a jump's page is on
/// its way), and the text's rest after it decides (`textRested`): the listening sentence on
/// screen follows again, so the next change moves the text as usual; off screen stays
/// detached, the text where the user put it. Detached, the voice reaching what is shown
/// follows again too: a change to a sentence that starts on screen, with the text at rest and
/// quiet, is followed (`sentenceChanged`). An explicit action follows at once (`engage`):
/// Play (playback starting, from any control), Read from Here, Back to Listening Position,
/// the reader's headphones, or the book opening at the sentence. The owner (requests-11):
/// "the auto scroll on every sentence change won't work if I scrolled the text myself".
struct ReadAlong: Equatable {
    enum Mode: Equatable {
        case following
        case detached
    }

    /// Detached until the text first follows: the book opening at the listening sentence
    /// engages through its reveal; one opened at its reading position stays detached until
    /// an explicit action, a user's move resting with the sentence on screen, or the voice
    /// reaching what is shown.
    private(set) var mode = Mode.detached
    /// A move of the user's is under way, from its start until the text comes to rest
    /// (detached meanwhile): where the sentence is mid-move is not where the move leaves it.
    private(set) var isUserMoving = false

    /// An explicit reveal: the text follows from now on.
    mutating func engage() {
        mode = .following
        isUserMoving = false
    }

    /// The user moved the text (a drag or fling, a page turn, the status bar's tap, a scrub
    /// that moved, VoiceOver's scroll or Position in Chapter, a jump, a chapter button):
    /// detached until the move's rest decides (`textRested`).
    mutating func userMoved() {
        mode = .detached
        isUserMoving = true
    }

    /// The text came to rest; `listeningOnScreen`: some of the listening sentence is on
    /// screen (Back to Listening Position's test: in the follow band, above the reader's
    /// compact player when it is up; in the paged turns, on the page shown). After the
    /// user's move it decides: on screen, following again; off screen (or no sentence),
    /// detached. Any other rest (following's own move, a reveal's glide, a new layout)
    /// changes nothing. True when it decided.
    @discardableResult
    mutating func textRested(listeningOnScreen: Bool) -> Bool {
        guard isUserMoving else { return false }
        isUserMoving = false
        mode = listeningOnScreen ? .following : .detached
        return true
    }

    /// The listening sentence changed from `previous` to `mark`: playback starting (from any
    /// control) reveals it and follows; another sentence, read aloud or moved while paused,
    /// is followed while following and not held. Detached at rest (not during the user's
    /// move), the change to a sentence that starts on screen (`startsOnScreen`: the voice
    /// reached what is shown) follows again and is followed, unless held; any other change
    /// moves nothing. Pausing, resuming the same sentence's mark and nil → paused move
    /// nothing.
    mutating func sentenceChanged(
        from previous: ListeningMark?, to mark: ListeningMark, startsOnScreen: Bool, isHeld: Bool
    ) -> AutoFollow.Move? {
        if previous?.isActive != true, mark.isActive {
            engage()
            return .reveal
        }
        // Another sentence of the stored text: the same sentence at other offsets (the book's
        // shown text changed, decision 121) is no change.
        guard let previous, previous.chapterIndex != mark.chapterIndex || previous.storedRange != mark.storedRange,
            !isHeld
        else {
            return nil
        }
        switch mode {
        case .following:
            return .follow
        case .detached:
            guard !isUserMoving, startsOnScreen else { return nil }
            mode = .following
            return .follow
        }
    }
}

/// The reader's headphones (requests-10): whether opening the player brings the listening
/// sentence above it. Always while this book is the one open for listening, playing or
/// paused, however far the listener scrolled, also from a paused sentence off screen (the
/// owner: "when tapping the headphone button from the reading screen … trigger an auto
/// scroll so that the highlight sentence is at the upper part of the screen"); never for
/// another book's player, or with no listening sentence here.
enum PlayerReveal {
    static func wanted(isOpenHere: Bool, hasSentence: Bool) -> Bool {
        isOpenHere && hasSentence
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
