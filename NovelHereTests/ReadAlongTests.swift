import CoreGraphics
import Testing
@testable import NovelHere

/// requests-10 decision 64, requests-11 decision 73: read-along. While it follows, every
/// change of the listening sentence moves the text unless held; the user's own move detaches
/// it while it lasts, and the move's rest decides: the sentence on screen follows again, off
/// screen stays detached. Detached at rest, the voice reaching a sentence that starts on
/// screen follows again; an explicit action (Play, Read from Here, Back to Listening Position,
/// the headphones, the book opening at the sentence) always does.
struct ReadAlongTests {
    private let first = ListeningMark(chapterIndex: 3, utf16Range: 100..<140, isActive: true)
    private let second = ListeningMark(chapterIndex: 3, utf16Range: 140..<190, isActive: true)
    private let third = ListeningMark(chapterIndex: 3, utf16Range: 190..<230, isActive: true)

    private var following: ReadAlong {
        var readAlong = ReadAlong()
        readAlong.engage()
        return readAlong
    }

    /// The user's move, still under way.
    private var moving: ReadAlong {
        var readAlong = following
        readAlong.userMoved()
        return readAlong
    }

    /// The user's move came to rest with the sentence off screen.
    private var detached: ReadAlong {
        var readAlong = moving
        readAlong.textRested(listeningOnScreen: false)
        return readAlong
    }

    @Test func followsEverySentenceWhileFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first, to: second, startsOnScreen: false, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        #expect(readAlong.sentenceChanged(from: second, to: third, startsOnScreen: true, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
    }

    /// A finger, the menu, a scrub or the second after a touch: that change moves nothing and
    /// is not owed; the mode stays, and the next change asks again.
    @Test func aHoldSkipsTheChangeAndKeepsFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first, to: second, startsOnScreen: false, isHeld: true) == nil)
        #expect(readAlong.mode == .following)
        #expect(readAlong.sentenceChanged(from: second, to: third, startsOnScreen: false, isHeld: false) == .follow)
    }

    /// While the user's move lasts (a drag, a fling, a turn, a jump's page on its way),
    /// nothing follows, whatever the voice reaches; the move's rest decides.
    @Test func nothingFollowsWhileTheUserMoves() {
        var readAlong = moving
        #expect(readAlong.mode == .detached)
        #expect(readAlong.isUserMoving)
        #expect(readAlong.sentenceChanged(from: first, to: second, startsOnScreen: true, isHeld: false) == nil)
        #expect(readAlong.sentenceChanged(from: second.paused, to: third.paused, startsOnScreen: true, isHeld: false) == nil)
        #expect(readAlong.mode == .detached)
        #expect(readAlong.isUserMoving)
        // Another move (a drag after a fling) changes nothing.
        readAlong.userMoved()
        #expect(readAlong.isUserMoving)
    }

    /// The owner's case (requests-11): a scroll that keeps the sentence on screen, and the
    /// next change moves the text again.
    @Test func aRestWithTheSentenceOnScreenFollowsAgain() {
        var readAlong = moving
        let decided = readAlong.textRested(listeningOnScreen: true)
        #expect(decided)
        #expect(readAlong.mode == .following)
        #expect(!readAlong.isUserMoving)
        #expect(readAlong.sentenceChanged(from: first, to: second, startsOnScreen: false, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
    }

    /// The sentence scrolled (or a page turned, or a jump made) off screen: the text stays
    /// where the user put it, change after change, until the voice reaches what is shown or
    /// an explicit action.
    @Test func aRestWithTheSentenceOffScreenStaysDetached() {
        var readAlong = moving
        let decided = readAlong.textRested(listeningOnScreen: false)
        #expect(decided)
        #expect(readAlong.mode == .detached)
        #expect(!readAlong.isUserMoving)
        #expect(readAlong.sentenceChanged(from: first, to: second, startsOnScreen: false, isHeld: false) == nil)
        #expect(readAlong.sentenceChanged(from: second, to: third, startsOnScreen: false, isHeld: false) == nil)
        #expect(readAlong.sentenceChanged(from: second.paused, to: third.paused, startsOnScreen: false, isHeld: false) == nil)
        #expect(readAlong.mode == .detached)
        // Back to Listening Position, Read from Here, the headphones, the book opening at the
        // sentence: an explicit reveal, then every change is followed again.
        readAlong.engage()
        #expect(readAlong.mode == .following)
        #expect(readAlong.sentenceChanged(from: third, to: second, startsOnScreen: false, isHeld: false) == .follow)
    }

    /// Detached at rest, the voice reaching a sentence that starts on screen (the listener
    /// scrolled ahead): that change is followed, and so is every one after it.
    @Test func theVoiceReachingTheScreenFollowsAgain() {
        var readAlong = detached
        #expect(readAlong.sentenceChanged(from: first, to: second, startsOnScreen: true, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        #expect(readAlong.sentenceChanged(from: second, to: third, startsOnScreen: false, isHeld: false) == .follow)
    }

    /// Held (a finger, the menu, the second after a touch), the voice reaching the screen
    /// moves nothing and stays detached; the next change, quiet, asks again.
    @Test func aHeldChangeOnScreenWaitsForTheNext() {
        var readAlong = detached
        #expect(readAlong.sentenceChanged(from: first, to: second, startsOnScreen: true, isHeld: true) == nil)
        #expect(readAlong.mode == .detached)
        #expect(readAlong.sentenceChanged(from: second, to: third, startsOnScreen: true, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
    }

    /// Paused, the same rule: a control's skip that lands on screen follows again.
    @Test func aPausedSentenceMovedOnScreenFollowsAgain() {
        var readAlong = detached
        #expect(readAlong.sentenceChanged(from: first.paused, to: second.paused, startsOnScreen: false, isHeld: false) == nil)
        #expect(readAlong.sentenceChanged(from: second.paused, to: third.paused, startsOnScreen: true, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
    }

    /// Only the rest of the user's move decides: a rest of following's own move, a reveal's
    /// glide or a new layout changes no mode, wherever it leaves the sentence; a second rest
    /// of the same move changes nothing either.
    @Test func otherRestsChangeNothing() {
        var readAlong = following
        let followingDecided = readAlong.textRested(listeningOnScreen: false)
        #expect(!followingDecided)
        #expect(readAlong.mode == .following)
        var opened = ReadAlong()
        let openedDecided = opened.textRested(listeningOnScreen: true)
        #expect(!openedDecided)
        #expect(opened.mode == .detached)
        var rested = detached
        let secondDecided = rested.textRested(listeningOnScreen: true)
        #expect(!secondDecided)
        #expect(rested.mode == .detached)
    }

    /// An explicit action during the user's move (Back to Listening Position mid-fling)
    /// follows at once, and the move's end decides nothing.
    @Test func anExplicitActionEndsTheMove() {
        var readAlong = moving
        readAlong.engage()
        #expect(readAlong.mode == .following)
        #expect(!readAlong.isUserMoving)
        let decided = readAlong.textRested(listeningOnScreen: false)
        #expect(!decided)
        #expect(readAlong.mode == .following)
    }

    /// Playback starting, from any control (Play): an explicit reveal, and following, whatever
    /// the mode, the move or the hold.
    @Test func playbackStartingRevealsAndFollowsWhateverTheState() {
        var readAlong = detached
        #expect(readAlong.sentenceChanged(from: first.paused, to: second, startsOnScreen: false, isHeld: true) == .reveal)
        #expect(readAlong.mode == .following)
        var opened = ReadAlong()
        #expect(opened.sentenceChanged(from: nil, to: first, startsOnScreen: false, isHeld: true) == .reveal)
        #expect(opened.mode == .following)
        var resumed = detached
        #expect(resumed.sentenceChanged(from: first.paused, to: first, startsOnScreen: false, isHeld: false) == .reveal)
        #expect(resumed.mode == .following)
        var midMove = moving
        #expect(midMove.sentenceChanged(from: first.paused, to: first, startsOnScreen: false, isHeld: true) == .reveal)
        #expect(midMove.mode == .following)
        #expect(!midMove.isUserMoving)
    }

    /// A skip while paused (Go Back, a chapter button, Siri, the lock screen) is followed
    /// while following, so the listener sees where it landed; detached, only when it lands on
    /// screen.
    @Test func aPausedSentenceMovingFollowsWhileFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first.paused, to: second.paused, startsOnScreen: false, isHeld: false) == .follow)
        var away = detached
        #expect(away.sentenceChanged(from: first.paused, to: second.paused, startsOnScreen: false, isHeld: false) == nil)
        #expect(away.mode == .detached)
    }

    @Test func nothingMovesForAPauseOrTheSameSentence() {
        for start in [following, detached, moving] {
            for onScreen in [false, true] {
                var readAlong = start
                #expect(readAlong.sentenceChanged(from: first, to: first.paused, startsOnScreen: onScreen, isHeld: false) == nil)
                #expect(readAlong.sentenceChanged(from: first, to: first, startsOnScreen: onScreen, isHeld: false) == nil)
                #expect(readAlong.sentenceChanged(from: nil, to: first.paused, startsOnScreen: onScreen, isHeld: false) == nil)
                #expect(readAlong == start)
            }
        }
    }

    /// Into the next chapter: the same rule, and following stays on.
    @Test func theNextChapterFollowsByTheSameRule() {
        let next = ListeningMark(chapterIndex: 4, utf16Range: 0..<30, isActive: true)
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: second, to: next, startsOnScreen: false, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        var away = detached
        #expect(away.sentenceChanged(from: second, to: next, startsOnScreen: false, isHeld: false) == nil)
        #expect(away.mode == .detached)
        // The same range in another chapter is another sentence.
        let sameRange = ListeningMark(chapterIndex: 4, utf16Range: 140..<190, isActive: true)
        var other = following
        #expect(other.sentenceChanged(from: second, to: sameRange, startsOnScreen: false, isHeld: false) == .follow)
    }

    /// Detached until the text first follows: a book opened at its reading position follows
    /// at its first explicit action, at a rest of the user's with the sentence on screen, or
    /// when the voice reaches what is shown.
    @Test func itStartsDetached() {
        #expect(ReadAlong().mode == .detached)
        #expect(!ReadAlong().isUserMoving)
        var opened = ReadAlong()
        #expect(opened.sentenceChanged(from: first, to: second, startsOnScreen: false, isHeld: false) == nil)
        opened.engage()
        #expect(opened.mode == .following)
        var scrolled = ReadAlong()
        scrolled.userMoved()
        scrolled.textRested(listeningOnScreen: true)
        #expect(scrolled.mode == .following)
        var reached = ReadAlong()
        #expect(reached.sentenceChanged(from: first, to: second, startsOnScreen: true, isHeld: false) == .follow)
        #expect(reached.mode == .following)
    }
}

/// The read-along line (decision 64), in screen points.
struct FollowLineTests {
    private func near(_ value: CGFloat, _ expected: CGFloat) -> Bool {
        abs(value - expected) < 0.001
    }

    @Test func theLineIsAFifthDownTheBand() {
        #expect(near(FollowLine.line(in: 62..<840), 217.6))
        #expect(near(FollowLine.line(in: 116..<778), 248.4))
        #expect(near(FollowLine.line(in: 116..<580), 208.8))
    }

    @Test func aTallSentenceIsRaisedButNotAboveTheMargin() {
        #expect(near(FollowLine.target(in: 116..<580, sentenceHeight: 30), 208.8))
        #expect(near(FollowLine.target(in: 116..<580, sentenceHeight: 414), 154))
        #expect(near(FollowLine.target(in: 116..<580, sentenceHeight: 600), 128))
    }

    @Test func continuousMovesWhatIsBelowTheLineOrAboveTheBand() {
        let band: Range<CGFloat> = 116..<580
        func moves(_ top: CGFloat) -> Bool {
            FollowLine.needsMove(top: top, bottom: top + 30, in: band, style: .continuous)
        }
        #expect(!moves(216))
        #expect(moves(217))
        #expect(!moves(150))
        #expect(!moves(116))
        #expect(moves(115))
    }

    /// The step style (Reduce Motion, VoiceOver) moves only past 60% of the band (62..<840:
    /// 528.8), above the band, or for a sentence running off its bottom and below its target.
    @Test func stepMovesOnlyPastSixTenthsOrOffTheBand() {
        let band: Range<CGFloat> = 62..<840
        func moves(_ top: CGFloat, _ bottom: CGFloat) -> Bool {
            FollowLine.needsMove(top: top, bottom: bottom, in: band, style: .step)
        }
        #expect(!moves(500, 554))
        #expect(moves(540, 594))
        #expect(moves(60, 114))
        // Runs past the bottom: its target is the line, 217.6.
        #expect(moves(400, 860))
        // Its target raised to 148.
        #expect(moves(220, 900))
        #expect(near(FollowLine.target(in: band, sentenceHeight: 680), 148))
        // Taller than the band and already at its target (74).
        #expect(!moves(76, 1_000))
        // The continuous style moves the first two.
        #expect(FollowLine.needsMove(top: 500, bottom: 554, in: band, style: .continuous))
    }

    /// A sentence starts on screen (decision 73: the voice reached what is shown) when its
    /// first line's top is in the band: not when only its later lines are (the first above
    /// the band's top), nor when it starts at or below the band's bottom.
    @Test func aSentenceStartsInsideTheBandByItsFirstLine() {
        let band: Range<CGFloat> = 116..<580
        #expect(FollowLine.startsInside(top: 116, of: band))
        #expect(FollowLine.startsInside(top: 115.6, of: band))
        #expect(FollowLine.startsInside(top: 300, of: band))
        #expect(FollowLine.startsInside(top: 579, of: band))
        #expect(!FollowLine.startsInside(top: 100, of: band))
        #expect(!FollowLine.startsInside(top: 580, of: band))
        #expect(!FollowLine.startsInside(top: 700, of: band))
    }
}

/// The reader's headphones (requests-10): whether opening the player brings the sentence
/// above it.
struct PlayerRevealTests {
    /// This book open for listening, playing or paused: always, even with the sentence
    /// scrolled far off screen (the owner's words).
    @Test func thisBooksSentenceIsAlwaysRevealed() {
        #expect(PlayerReveal.wanted(isOpenHere: true, hasSentence: true))
    }

    /// Another book's player, or none, or no sentence here: nothing moves.
    @Test func anotherBookOrNoSentenceNeverReveals() {
        #expect(!PlayerReveal.wanted(isOpenHere: false, hasSentence: true))
        #expect(!PlayerReveal.wanted(isOpenHere: true, hasSentence: false))
        #expect(!PlayerReveal.wanted(isOpenHere: false, hasSentence: false))
    }
}

/// The headphones' reveal's timing (requests-10): armed by the headphones, made once the
/// sheet's frame has stayed the same for 150 ms, or after 0.6 s with no frame at all; the
/// sheet going, or the user moving the text first, drops it.
struct PlayerRevealTimingTests {
    private let rising = CGRect(x: 8, y: 700, width: 386, height: 133.3)
    private let compact = CGRect(x: 8, y: 578.9, width: 386, height: 254.4)

    @Test func armingWaitsForTheFallback() {
        var timing = PlayerRevealTiming()
        #expect(!timing.isArmed)
        #expect(timing.arm() == .wait(.milliseconds(600)))
        #expect(timing.isArmed)
        // No frame came: made at the fallback, once.
        #expect(timing.fire() == true)
        #expect(!timing.isArmed)
        #expect(timing.fire() == false)
    }

    /// Each new frame starts the 150 ms settle again, in place of the fallback or the last
    /// settle; the same frame again leaves the wait running.
    @Test func eachNewFrameStartsTheSettleAgain() {
        var timing = PlayerRevealTiming()
        _ = timing.arm()
        #expect(timing.sheetReported(rising, previous: nil) == .wait(.milliseconds(150)))
        #expect(timing.sheetReported(compact, previous: rising) == .wait(.milliseconds(150)))
        #expect(timing.sheetReported(compact, previous: compact) == .keep)
        #expect(timing.isArmed)
        #expect(timing.fire() == true)
        // Made: the sheet moving afterwards (a drag, compact to large) moves nothing.
        #expect(timing.sheetReported(rising, previous: compact) == .keep)
        #expect(timing.fire() == false)
    }

    /// The sheet going, before or after its first frame, drops the reveal.
    @Test func theSheetGoingDropsIt() {
        var early = PlayerRevealTiming()
        _ = early.arm()
        #expect(early.sheetReported(nil, previous: nil) == .cancel)
        #expect(early.fire() == false)
        var late = PlayerRevealTiming()
        _ = late.arm()
        _ = late.sheetReported(compact, previous: nil)
        #expect(late.sheetReported(nil, previous: compact) == .cancel)
        #expect(!late.isArmed)
        #expect(late.fire() == false)
    }

    /// The user moving the text under the compact sheet first drops it; frames reported
    /// without the headphones' arming (the player opened large, or after the reveal) wait
    /// for nothing.
    @Test func aUserMoveDropsItAndFramesAloneWaitForNothing() {
        var timing = PlayerRevealTiming()
        _ = timing.arm()
        #expect(timing.disarm() == .cancel)
        #expect(timing.fire() == false)
        var unarmed = PlayerRevealTiming()
        #expect(unarmed.sheetReported(compact, previous: nil) == .keep)
        #expect(unarmed.fire() == false)
    }
}
