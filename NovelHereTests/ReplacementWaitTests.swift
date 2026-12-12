import Testing
@testable import NovelHere

/// What the reader says and offers while a chapter waits for the book's text replacements
/// (decision 121: a rule has no time limit, so the wait is told and has a way out).
@MainActor struct ReplacementWaitTests {
    /// A read of chapter 3 found waiting.
    private func waitingRead(_ waits: inout ReplacementWaits) {
        let read = waits.began(chapter: 3)
        waits.answered(read, isWaiting: true)
    }

    /// The book's text changes while a read waits: the hold's number.
    private func textChanged(_ waits: inout ReplacementWaits) throws -> Int {
        let hold = waits.textChanged()
        return try #require(hold)
    }

    /// A read is only said to wait once the library was found replacing its chapter, and
    /// until it ends.
    @Test func aReadWaitsFromWhenItIsFoundUntilItEnds() {
        var waits = ReplacementWaits()
        let read = waits.began(chapter: 3)
        #expect(!waits.isWaiting)
        #expect(waits.chapter(of: read) == 3)
        waits.answered(read, isWaiting: true)
        #expect(waits.isWaiting)
        #expect(waits.waiting == [read])
        waits.ended(read)
        #expect(!waits.isWaiting)
        #expect(waits.chapter(of: read) == nil)
    }

    /// The words stay while any read waits: one chapter coming does not end another's wait.
    @Test func theWaitLastsWhileAnyReadWaits() {
        var waits = ReplacementWaits()
        let first = waits.began(chapter: 3)
        let second = waits.began(chapter: 4)
        #expect(first != second)
        waits.answered(first, isWaiting: true)
        waits.answered(second, isWaiting: true)
        waits.ended(first)
        #expect(waits.isWaiting)
        waits.ended(second)
        #expect(!waits.isWaiting)
    }

    /// A read that ended before the library answered is not counted: nothing would end it.
    /// Neither is one whose chapter is not being replaced.
    @Test func aReadThatEndedOrDoesNotWaitIsNeverCounted() {
        var waits = ReplacementWaits()
        let ended = waits.began(chapter: 0)
        waits.ended(ended)
        waits.answered(ended, isWaiting: true)
        #expect(!waits.isWaiting)
        let quick = waits.began(chapter: 1)
        waits.answered(quick, isWaiting: false)
        #expect(!waits.isWaiting)
    }

    /// A change of the text while nothing waited holds nothing, and what a read of the old
    /// text reports afterward changes nothing. The same chapter asked for again is a read
    /// of its own.
    @Test func aChangeOfTheTextEndsTheReadsOfTheOldText() {
        var waits = ReplacementWaits()
        let old = waits.began(chapter: 3)
        let hold = waits.textChanged()
        #expect(hold == nil)
        #expect(!waits.isWaiting)
        #expect(waits.chapter(of: old) == nil)
        waits.answered(old, isWaiting: true)
        #expect(!waits.isWaiting)
        let again = waits.began(chapter: 3)
        #expect(again != old)
        waits.answered(again, isWaiting: true)
        waits.ended(old)
        #expect(waits.isWaiting)
        waits.ended(again)
        #expect(!waits.isWaiting)
    }

    /// A rule change that leaves the chapter slow (the slow rule's Replace With edited, one
    /// of two slow rules switched off) must not take the words away, nor the bars of a book
    /// that cannot open: the wait is held from the change until the chapter, asked for
    /// again, is found waiting again, with no gap between.
    @Test func aRuleChangeThatLeavesTheChapterSlowKeepsTheWait() throws {
        var waits = ReplacementWaits()
        let old = waits.began(chapter: 3)
        waits.answered(old, isWaiting: true)
        let hold = try textChanged(&waits)
        #expect(waits.isWaiting)
        #expect(waits.isHeld)
        #expect(waits.waiting.isEmpty)
        waits.ended(old)
        #expect(waits.isWaiting)
        // Read again under the new rules; the library is asked about it after the delay.
        let again = waits.began(chapter: 3)
        waits.holdDelayPassed(hold)
        #expect(waits.isWaiting)
        waits.answered(again, isWaiting: true)
        #expect(!waits.isHeld)
        #expect(waits.isWaiting)
        waits.ended(again)
        #expect(!waits.isWaiting)
    }

    /// A rule change that cures the chapter: the wait ends as soon as the chapter read
    /// again is there, without waiting out the delay.
    @Test func aRuleChangeThatCuresTheChapterEndsTheWait() throws {
        var waits = ReplacementWaits()
        let old = waits.began(chapter: 3)
        waits.answered(old, isWaiting: true)
        let hold = try textChanged(&waits)
        let again = waits.began(chapter: 3)
        #expect(waits.isWaiting)
        waits.ended(again)
        #expect(!waits.isWaiting)
        waits.holdDelayPassed(hold)
        #expect(!waits.isWaiting)
    }

    /// The hold ends at the delay when no chapter was asked for again, and when the ones
    /// asked for again do not wait.
    @Test func theHoldEndsOnceTheNewReadsAreKnown() throws {
        var waits = ReplacementWaits()
        waitingRead(&waits)
        let unasked = try textChanged(&waits)
        waits.holdDelayPassed(unasked)
        #expect(!waits.isWaiting)

        waitingRead(&waits)
        let hold = try textChanged(&waits)
        let first = waits.began(chapter: 3)
        let second = waits.began(chapter: 4)
        waits.holdDelayPassed(hold)
        waits.answered(first, isWaiting: false)
        #expect(waits.isWaiting)
        waits.answered(second, isWaiting: false)
        #expect(!waits.isWaiting)
    }

    /// Two changes one after the other: the wait is held from the first on, and the delay
    /// of the first hold does not end the second.
    @Test func aSecondChangeHoldsTheWaitAnew() throws {
        var waits = ReplacementWaits()
        waitingRead(&waits)
        let first = try textChanged(&waits)
        let second = try textChanged(&waits)
        #expect(first != second)
        waits.holdDelayPassed(first)
        #expect(waits.isWaiting)
        waits.holdDelayPassed(second)
        #expect(!waits.isWaiting)
    }

    // MARK: - Who waits

    /// Work goes on while somebody waits for it; the last asker to leave is told so, once.
    @Test func theLastAskerToLeaveIsTheOneThatEndsTheWork() {
        var awaiters = Awaiters<Int>()
        let first = awaiters.join(4)
        let second = awaiters.join(4)
        let other = awaiters.join(5)
        // An asker leaves twice when its task was canceled: by the cancellation, and when
        // its wait returns.
        let left = [
            awaiters.leave(4, token: first), awaiters.leave(4, token: first), awaiters.leave(4, token: second),
            awaiters.leave(4, token: second), awaiters.leave(5, token: other),
        ]
        #expect(left == [false, false, true, false, true])
    }

    /// The reader is told of a wait only while an asker that is not quiet waits: a mark's
    /// read keeps the chapter coming but says nothing on the page, and a chapter everyone
    /// left (the reader jumped away) is no longer said to wait.
    @Test func onlyAskersThatAreNotQuietAreNoticed() {
        var awaiters = Awaiters<Int>()
        #expect(!awaiters.isNoticed(4))
        let mark = awaiters.join(4, quietly: true)
        #expect(!awaiters.isNoticed(4))
        let page = awaiters.join(4)
        #expect(awaiters.isNoticed(4))
        let pageWasLast = awaiters.leave(4, token: page)
        #expect(!pageWasLast)
        #expect(!awaiters.isNoticed(4))
        let markWasLast = awaiters.leave(4, token: mark)
        #expect(markWasLast)
    }

    /// The bars come by themselves only while the book cannot open for its replacements:
    /// not for an opening that is just under way, and not once the book reads.
    @Test func theBarsAreOfferedWhileTheBookCannotOpenForItsReplacements() {
        #expect(ReaderControls.areOfferedWhileOpening(phase: .opening, isApplyingReplacements: true))
        #expect(!ReaderControls.areOfferedWhileOpening(phase: .opening, isApplyingReplacements: false))
        #expect(!ReaderControls.areOfferedWhileOpening(phase: .reading, isApplyingReplacements: true))
        #expect(!ReaderControls.areOfferedWhileOpening(phase: .failed("x"), isApplyingReplacements: true))
    }
}
