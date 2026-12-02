import CoreGraphics
import Testing
@testable import HereBook

/// requests-10 decision 64: read-along. While it follows, every change of the listening
/// sentence moves the text unless held; the user's own move detaches it; a rest of the user's
/// move with the sentence in the band's upper third (not after a move back to re-read), the
/// voice catching up with what is shown once the text is at rest, and the explicit reveals
/// follow again. The band is the reader's with the bars and the compact player (116..<580)
/// unless noted.
struct ReadAlongTests {
    private let band: Range<CGFloat> = 116..<580
    private let first = ListeningMark(chapterIndex: 3, utf16Range: 100..<140, isActive: true)
    private let second = ListeningMark(chapterIndex: 3, utf16Range: 140..<190, isActive: true)

    private var following: ReadAlong {
        var readAlong = ReadAlong()
        readAlong.engage()
        return readAlong
    }

    /// The user's move from `spot` is under way: its rest has not come yet.
    private func moved(from spot: FollowSpot = .away) -> ReadAlong {
        var readAlong = following
        readAlong.userMoved(from: spot)
        return readAlong
    }

    /// The user's move from `spot` came to rest with the sentence off screen: detached.
    private func detached(from spot: FollowSpot = .away) -> ReadAlong {
        var readAlong = moved(from: spot)
        readAlong.rested(at: .away)
        return readAlong
    }

    private func line(_ top: CGFloat) -> FollowSpot {
        .line(top: top, band: band)
    }

    @Test func followsEverySentenceWhileFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first, to: second, spot: .away, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        let third = ListeningMark(chapterIndex: 3, utf16Range: 190..<230, isActive: true)
        #expect(readAlong.sentenceChanged(from: second, to: third, spot: .away, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
    }

    /// A finger, the menu, a scrub or the second after a touch: that change moves nothing and
    /// is not owed; the mode stays, and the next change asks again.
    @Test func aHoldSkipsTheChangeAndKeepsFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first, to: second, spot: .away, isHeld: true) == nil)
        #expect(readAlong.mode == .following)
        let third = ListeningMark(chapterIndex: 3, utf16Range: 190..<230, isActive: true)
        #expect(readAlong.sentenceChanged(from: second, to: third, spot: .away, isHeld: false) == .follow)
    }

    @Test func aUserMoveDetaches() {
        var readAlong = following
        readAlong.userMoved(from: line(209))
        #expect(readAlong.mode == .detached)
        #expect(readAlong.moveStart == line(209))
        #expect(readAlong.isUserMoving)
        #expect(readAlong.sentenceChanged(from: first, to: second, spot: line(400), isHeld: false) == nil)
        #expect(readAlong.mode == .detached)
    }

    /// A move forward, or one that brings the sentence back from above or below the screen,
    /// following again at its rest in the upper third (116 to 270.7).
    @Test func aRestInTheUpperThirdFollowsAgain() {
        var pushedUp = moved(from: line(500))
        #expect(pushedUp.rested(at: line(260)) == true)
        #expect(pushedUp.mode == .following)
        #expect(pushedUp.moveStart == nil)
        #expect(!pushedUp.isUserMoving)
        var fromAway = moved(from: .away)
        #expect(fromAway.rested(at: line(200)) == true)
        #expect(fromAway.mode == .following)
        var fromAbove = moved(from: line(-300))
        #expect(fromAbove.rested(at: line(250)) == true)
        #expect(fromAbove.mode == .following)
        // Following already: a rest changes nothing.
        var readAlong = following
        #expect(readAlong.rested(at: line(500)) == false)
        #expect(readAlong.mode == .following)
    }

    /// A move that carried the sentence down the screen (back to re-read) never follows
    /// again at its rest; within 4 points it is no move down. Below the upper third, no rest
    /// follows again.
    @Test func aMoveBackToReReadStaysDetached() {
        var readAlong = moved(from: line(209))
        #expect(readAlong.rested(at: line(250)) == false)
        #expect(readAlong.mode == .detached)
        #expect(!readAlong.isUserMoving)
        #expect(readAlong.rested(at: line(212)) == true)
        #expect(readAlong.mode == .following)
        var pushed = moved(from: line(500))
        #expect(pushed.rested(at: line(300)) == false)
        #expect(pushed.mode == .detached)
    }

    @Test func aRestAwayOrOnAnotherPageStaysDetached() {
        var readAlong = moved()
        #expect(readAlong.rested(at: .away) == false)
        #expect(readAlong.mode == .detached)
        #expect(readAlong.rested(at: .onPage) == true)
        #expect(readAlong.mode == .following)
    }

    /// Detached, a change whose sentence starts at or above the line (208.8 + 8) or on the
    /// page shown follows again, and is followed; while held, it follows again but moves
    /// nothing.
    @Test func theVoiceCatchingUpFollowsAgain() {
        var caughtUp = detached()
        #expect(caughtUp.sentenceChanged(from: first, to: second, spot: line(150), isHeld: false) == .follow)
        #expect(caughtUp.mode == .following)
        var below = detached()
        #expect(below.sentenceChanged(from: first, to: second, spot: line(230), isHeld: false) == nil)
        #expect(below.mode == .detached)
        var onPage = detached()
        #expect(onPage.sentenceChanged(from: first, to: second, spot: .onPage, isHeld: false) == .follow)
        #expect(onPage.mode == .following)
        var held = detached()
        #expect(held.sentenceChanged(from: first, to: second, spot: line(150), isHeld: true) == nil)
        #expect(held.mode == .following)
        // Above the band is not caught up.
        var above = detached()
        #expect(above.sentenceChanged(from: first, to: second, spot: line(100), isHeld: false) == nil)
        #expect(above.mode == .detached)
    }

    /// Mid-drag, mid-fling, mid-turn or while a jump's chapter loads, the sentence passing
    /// the line is not the voice catching up: following then would pull the text back from
    /// where the user takes it. The move's rest decides, and after it the voice catches up.
    @Test func theVoiceCatchesUpOnlyWithTheTextAtRest() {
        var readAlong = moved(from: line(209))
        #expect(readAlong.sentenceChanged(from: first, to: second, spot: line(150), isHeld: false) == nil)
        #expect(readAlong.sentenceChanged(from: first, to: second, spot: .onPage, isHeld: true) == nil)
        #expect(readAlong.mode == .detached)
        #expect(readAlong.isUserMoving)
        // A read-ahead: the move carried the sentence above the screen, and it rests there.
        #expect(readAlong.rested(at: line(-200)) == false)
        #expect(!readAlong.isUserMoving)
        #expect(readAlong.sentenceChanged(from: first, to: second, spot: line(-170), isHeld: false) == nil)
        // The voice reaches the part above the line.
        #expect(readAlong.sentenceChanged(from: first, to: second, spot: line(150), isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        // Playback starting reveals whatever the move.
        var starting = moved(from: line(209))
        #expect(starting.sentenceChanged(from: first.paused, to: first, spot: .away, isHeld: true) == .reveal)
        #expect(!starting.isUserMoving)
    }

    /// Playback starting, from any control: an explicit reveal, and following, whatever the
    /// mode, the hold or where the sentence is.
    @Test func playbackStartingRevealsAndFollowsWhateverTheState() {
        var readAlong = moved(from: line(209))
        #expect(readAlong.sentenceChanged(from: first.paused, to: second, spot: .away, isHeld: true) == .reveal)
        #expect(readAlong.mode == .following)
        var opened = ReadAlong()
        #expect(opened.sentenceChanged(from: nil, to: first, spot: .away, isHeld: true) == .reveal)
        #expect(opened.mode == .following)
        var resumed = detached()
        #expect(resumed.sentenceChanged(from: first.paused, to: first, spot: .away, isHeld: false) == .reveal)
    }

    /// A skip while paused (Go Back, a chapter button, Siri, the lock screen) is followed
    /// while following, so the listener sees where it landed; detached, nothing moves.
    @Test func aPausedSentenceMovingFollowsOnlyWhileFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first.paused, to: second.paused, spot: .away, isHeld: false) == .follow)
        var away = detached()
        #expect(away.sentenceChanged(from: first.paused, to: second.paused, spot: .away, isHeld: false) == nil)
        #expect(away.mode == .detached)
    }

    @Test func nothingMovesForAPauseOrTheSameSentence() {
        for start in [following, detached(from: line(150))] {
            var readAlong = start
            #expect(readAlong.sentenceChanged(from: first, to: first.paused, spot: line(150), isHeld: false) == nil)
            #expect(readAlong.sentenceChanged(from: first, to: first, spot: line(150), isHeld: false) == nil)
            #expect(readAlong.sentenceChanged(from: nil, to: first.paused, spot: line(150), isHeld: false) == nil)
            #expect(readAlong.mode == start.mode)
        }
    }

    /// Into the next chapter: the same rule, and following stays on.
    @Test func theNextChapterFollowsByTheSameRule() {
        let next = ListeningMark(chapterIndex: 4, utf16Range: 0..<30, isActive: true)
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: second, to: next, spot: .away, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        var away = detached()
        #expect(away.sentenceChanged(from: second, to: next, spot: .away, isHeld: false) == nil)
        var shown = detached()
        #expect(shown.sentenceChanged(from: second, to: next, spot: line(150), isHeld: false) == .follow)
        // The same range in another chapter is another sentence.
        let sameRange = ListeningMark(chapterIndex: 4, utf16Range: 140..<190, isActive: true)
        var other = following
        #expect(other.sentenceChanged(from: second, to: sameRange, spot: .away, isHeld: false) == .follow)
    }

    @Test func engageIsExplicit() {
        var readAlong = moved(from: line(400))
        #expect(readAlong.moveStart != nil)
        readAlong.engage()
        #expect(readAlong.mode == .following)
        #expect(readAlong.moveStart == nil)
        #expect(!readAlong.isUserMoving)
        #expect(ReadAlong().mode == .detached)
    }
}

/// The read-along line and its zones (decision 64), in screen points.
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

    @Test func theUpperThirdAndTheLineZones() {
        let band: Range<CGFloat> = 116..<580
        #expect(FollowLine.isInUpperThird(top: 116, of: band))
        #expect(FollowLine.isInUpperThird(top: 270, of: band))
        #expect(!FollowLine.isInUpperThird(top: 271, of: band))
        #expect(!FollowLine.isInUpperThird(top: 115.4, of: band))
        #expect(FollowLine.isAtOrAboveLine(top: 216.8, of: band))
        #expect(!FollowLine.isAtOrAboveLine(top: 217, of: band))
        #expect(!FollowLine.isAtOrAboveLine(top: 115.4, of: band))
        #expect(FollowSpot.line(top: 216.8, band: band).isCaughtUp)
        #expect(!FollowSpot.line(top: 217, band: band).isCaughtUp)
        #expect(FollowSpot.onPage.isCaughtUp)
        #expect(!FollowSpot.away.isCaughtUp)
    }
}

/// The reader's headphones (requests-10): whether opening the player brings the sentence
/// above it.
struct PlayerRevealTests {
    /// This book heard: always, even scrolled far away (the owner's words).
    @Test func heardHereAlwaysRevealsTheSentence() {
        #expect(PlayerReveal.wanted(isOpenHere: true, isAudible: true, isOnScreen: true))
        #expect(PlayerReveal.wanted(isOpenHere: true, isAudible: true, isOnScreen: false))
    }

    /// Paused: the lighter highlight is lifted above the sheet only while it is on screen.
    @Test func pausedRevealsOnlyASentenceOnScreen() {
        #expect(PlayerReveal.wanted(isOpenHere: true, isAudible: false, isOnScreen: true))
        #expect(!PlayerReveal.wanted(isOpenHere: true, isAudible: false, isOnScreen: false))
    }

    /// Another book's player, or none: nothing moves.
    @Test func anotherBookNeverReveals() {
        #expect(!PlayerReveal.wanted(isOpenHere: false, isAudible: true, isOnScreen: true))
        #expect(!PlayerReveal.wanted(isOpenHere: false, isAudible: false, isOnScreen: true))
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
