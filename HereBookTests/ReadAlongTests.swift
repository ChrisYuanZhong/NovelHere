import CoreGraphics
import Testing
@testable import HereBook

/// requests-10 decision 64: read-along, the owner's rule to the letter ("if user didn't
/// scroll the text since the last auto scroll, auto scroll on next sentence change"). While
/// it follows, every change of the listening sentence moves the text unless held; the user's
/// own move detaches it, and only an explicit action (Play, Read from Here, Back to Listening
/// Position, the headphones, the book opening at the sentence) follows again.
struct ReadAlongTests {
    private let first = ListeningMark(chapterIndex: 3, utf16Range: 100..<140, isActive: true)
    private let second = ListeningMark(chapterIndex: 3, utf16Range: 140..<190, isActive: true)
    private let third = ListeningMark(chapterIndex: 3, utf16Range: 190..<230, isActive: true)

    private var following: ReadAlong {
        var readAlong = ReadAlong()
        readAlong.engage()
        return readAlong
    }

    private var detached: ReadAlong {
        var readAlong = following
        readAlong.userMoved()
        return readAlong
    }

    @Test func followsEverySentenceWhileFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first, to: second, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        #expect(readAlong.sentenceChanged(from: second, to: third, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
    }

    /// A finger, the menu, a scrub or the second after a touch: that change moves nothing and
    /// is not owed; the mode stays, and the next change asks again.
    @Test func aHoldSkipsTheChangeAndKeepsFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first, to: second, isHeld: true) == nil)
        #expect(readAlong.mode == .following)
        #expect(readAlong.sentenceChanged(from: second, to: third, isHeld: false) == .follow)
    }

    /// The user's move detaches, and nothing but an explicit action follows again: no
    /// sentence change, read aloud or moved while paused, wherever the voice or the text is.
    @Test func aUserMoveDetachesUntilAnExplicitAction() {
        var readAlong = following
        readAlong.userMoved()
        #expect(readAlong.mode == .detached)
        #expect(readAlong.sentenceChanged(from: first, to: second, isHeld: false) == nil)
        #expect(readAlong.sentenceChanged(from: second, to: third, isHeld: false) == nil)
        #expect(readAlong.sentenceChanged(from: second.paused, to: third.paused, isHeld: false) == nil)
        #expect(readAlong.mode == .detached)
        // Another move changes nothing.
        readAlong.userMoved()
        #expect(readAlong.mode == .detached)
        // Back to Listening Position, Read from Here, the headphones, the book opening at the
        // sentence: an explicit reveal, then every change is followed again.
        readAlong.engage()
        #expect(readAlong.mode == .following)
        #expect(readAlong.sentenceChanged(from: third, to: second, isHeld: false) == .follow)
    }

    /// Playback starting, from any control (Play): an explicit reveal, and following, whatever
    /// the mode or the hold.
    @Test func playbackStartingRevealsAndFollowsWhateverTheState() {
        var readAlong = detached
        #expect(readAlong.sentenceChanged(from: first.paused, to: second, isHeld: true) == .reveal)
        #expect(readAlong.mode == .following)
        var opened = ReadAlong()
        #expect(opened.sentenceChanged(from: nil, to: first, isHeld: true) == .reveal)
        #expect(opened.mode == .following)
        var resumed = detached
        #expect(resumed.sentenceChanged(from: first.paused, to: first, isHeld: false) == .reveal)
        #expect(resumed.mode == .following)
    }

    /// A skip while paused (Go Back, a chapter button, Siri, the lock screen) is followed
    /// while following, so the listener sees where it landed; detached, nothing moves.
    @Test func aPausedSentenceMovingFollowsOnlyWhileFollowing() {
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: first.paused, to: second.paused, isHeld: false) == .follow)
        var away = detached
        #expect(away.sentenceChanged(from: first.paused, to: second.paused, isHeld: false) == nil)
        #expect(away.mode == .detached)
    }

    @Test func nothingMovesForAPauseOrTheSameSentence() {
        for start in [following, detached] {
            var readAlong = start
            #expect(readAlong.sentenceChanged(from: first, to: first.paused, isHeld: false) == nil)
            #expect(readAlong.sentenceChanged(from: first, to: first, isHeld: false) == nil)
            #expect(readAlong.sentenceChanged(from: nil, to: first.paused, isHeld: false) == nil)
            #expect(readAlong.mode == start.mode)
        }
    }

    /// Into the next chapter: the same rule, and following stays on.
    @Test func theNextChapterFollowsByTheSameRule() {
        let next = ListeningMark(chapterIndex: 4, utf16Range: 0..<30, isActive: true)
        var readAlong = following
        #expect(readAlong.sentenceChanged(from: second, to: next, isHeld: false) == .follow)
        #expect(readAlong.mode == .following)
        var away = detached
        #expect(away.sentenceChanged(from: second, to: next, isHeld: false) == nil)
        // The same range in another chapter is another sentence.
        let sameRange = ListeningMark(chapterIndex: 4, utf16Range: 140..<190, isActive: true)
        var other = following
        #expect(other.sentenceChanged(from: second, to: sameRange, isHeld: false) == .follow)
    }

    /// Detached until the text first follows: a book opened at its reading position follows
    /// at its first explicit action.
    @Test func itStartsDetached() {
        #expect(ReadAlong().mode == .detached)
        var opened = ReadAlong()
        #expect(opened.sentenceChanged(from: first, to: second, isHeld: false) == nil)
        opened.engage()
        #expect(opened.mode == .following)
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
