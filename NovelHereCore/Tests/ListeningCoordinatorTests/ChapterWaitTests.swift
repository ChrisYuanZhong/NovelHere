import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import ListeningCoordinator

/// A chapter waits for its book's text replacements without a time limit (decision 121), and
/// the coordinator reads chapters inside its gate: the wait must not hold the listener's
/// other commands, and must go on while the listener asks for nothing else.
@MainActor @Suite struct ChapterWaitTests {
    private func heldBook(grace: Duration) -> Harness {
        let harness = Harness()
        harness.coordinator.chapterReadGrace = grace
        harness.text.holdChapters(ofBook: Fixture.bookID)
        return harness
    }

    /// Opens the held book in a task of its own, which gives the open's error, nil when it
    /// opened; returns once the open waits for its chapter.
    private func opening(_ harness: Harness) async -> Task<PlaybackError?, Never> {
        let coordinator = harness.coordinator!
        let task = Task { () -> PlaybackError? in
            do throws(PlaybackError) {
                try await coordinator.open(bookID: Fixture.bookID, at: .bookStart)
                return nil
            } catch {
                return error
            }
        }
        await harness.waitUntil { harness.text.heldChapterCalls == 1 }
        return task
    }

    /// The open of a book whose chapter does not come holds the gate. A command that
    /// arrives is carried out all the same: the read gives way, the open ends having given
    /// way to the listener's later command (`PlaybackError.gaveWay`: no failure to show)
    /// and leaves playback as it was, and nothing waits for the chapter any more.
    @Test(.timeLimit(.minutes(1))) func aCommandIsNotHeldByAChapterThatWaitsForItsReplacements() async throws {
        let harness = heldBook(grace: .milliseconds(20))
        await harness.start()
        let opening = await opening(harness)
        #expect(harness.text.heldChapterCalls == 1)

        await harness.coordinator.pause()
        #expect(await opening.value == .gaveWay)
        #expect(harness.coordinator.book == nil)
        #expect(harness.text.heldChapterCalls == 0)
        // The command ran after the open, and its success is the last word.
        await harness.settle()
        #expect(harness.coordinator.snapshot.lastError == nil)

        // Asked again once the chapter comes, the book opens.
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        #expect(harness.coordinator.book?.bookID == Fixture.bookID)
    }

    /// A remote command (the lock screen's Pause) is as urgent as the app's own.
    @Test(.timeLimit(.minutes(1))) func aRemoteCommandIsNotHeldEither() async throws {
        let harness = heldBook(grace: .milliseconds(20))
        await harness.start()
        let opening = await opening(harness)
        await harness.coordinator.handle(.remoteCommand(.pause))
        #expect(await opening.value == .gaveWay)
        await harness.settle()
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    /// While the listener asks for nothing else, the chapter is waited for however long it
    /// takes: there is no time limit, and what is not a command (the timer's due work) waits
    /// with it rather than taking the chapter away.
    @Test(.timeLimit(.minutes(1))) func aSlowChapterIsWaitedForWhileNothingElseIsAsked() async throws {
        let harness = heldBook(grace: .milliseconds(20))
        await harness.start()
        let opening = await opening(harness)
        let due = Task { await harness.coordinator.runDueWork() }
        // Many times the grace.
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.coordinator.book == nil)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        #expect(await opening.value == nil)
        await due.value
        #expect(harness.coordinator.book?.bookID == Fixture.bookID)
    }

    /// A chapter that is merely being read (it comes in milliseconds) is not taken away by
    /// a command that happens to arrive: under the grace the command waits its turn.
    @Test(.timeLimit(.minutes(1))) func aCommandWaitsForAChapterThatIsJustBeingRead() async throws {
        let harness = heldBook(grace: .seconds(600))
        await harness.start()
        let opening = await opening(harness)
        let pausing = Task { await harness.coordinator.pause() }
        for _ in 0..<200 { await Task.yield() }
        #expect(harness.text.heldChapterCalls == 1)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        #expect(await opening.value == nil)
        await pausing.value
        #expect(harness.coordinator.book?.bookID == Fixture.bookID)
    }

    /// Playback that reaches a chapter that does not come: a command still gets through,
    /// and what was queued plays on.
    @Test(.timeLimit(.minutes(1))) func playbackWaitingForTheNextChapterStillTakesCommands() async throws {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [2])])
        harness.coordinator.chapterReadGrace = .milliseconds(20)
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        // The rule comes into effect now: the chapters in use are read again, and wait.
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let change = Task { await harness.coordinator.handleTextChange(.textChanged(bookID: Fixture.bookID)) }
        await harness.waitUntil { harness.text.heldChapterCalls == 1 }

        await harness.coordinator.pause()
        await change.value
        await harness.settle()
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.snapshot.state != .playing)
    }

    /// A command that waits for a chapter says so in the snapshot (the play state does not
    /// change until the chapter comes): first that it waits, then that the wait is long,
    /// with everything else as it was; and nothing of it once the chapter has come.
    @Test(.timeLimit(.minutes(1))) func aWaitForAChapterIsPublished() async throws {
        let harness = heldBook(grace: .seconds(600))
        harness.coordinator.chapterWaitShownAfter = .milliseconds(20)
        harness.coordinator.chapterWaitLongAfter = .milliseconds(150)
        await harness.start()
        let before = harness.coordinator.snapshot
        #expect(before.chapterWait == nil)
        var snapshots = harness.coordinator.snapshots().makeAsyncIterator()
        _ = await snapshots.next()

        let opening = await opening(harness)
        var expected = before
        expected.chapterWait = ChapterWait(bookID: Fixture.bookID, chapterIndex: 0, isLong: false)
        #expect(await snapshots.next() == expected)
        expected.chapterWait?.isLong = true
        #expect(await snapshots.next() == expected)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        #expect(await opening.value == nil)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.snapshot.book?.bookID == Fixture.bookID)
    }

    /// A chapter that comes at once is not worth a word: no snapshot says it was waited for.
    @Test(.timeLimit(.minutes(1))) func aChapterThatComesAtOnceIsNotPublishedAsAWait() async throws {
        let harness = Harness()
        harness.coordinator.chapterWaitShownAfter = .seconds(600)
        harness.coordinator.chapterWaitLongAfter = .seconds(1200)
        await harness.start()
        let seen = Task { () -> Bool in
            for await snapshot in harness.coordinator.snapshots() {
                if snapshot.chapterWait != nil { return true }
                if snapshot.book != nil { return false }
            }
            return false
        }
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        #expect(await seen.value == false)
    }

    /// The read that gives way to a command takes its sign with it: the open that gave
    /// way leaves no wait in the snapshot.
    @Test(.timeLimit(.minutes(1))) func aWaitGivenUpIsNoLongerPublished() async throws {
        let harness = heldBook(grace: .milliseconds(60))
        harness.coordinator.chapterWaitShownAfter = .milliseconds(10)
        harness.coordinator.chapterWaitLongAfter = .milliseconds(20)
        await harness.start()
        let opening = await opening(harness)
        await harness.waitUntil { harness.coordinator.snapshot.chapterWait?.isLong == true }
        #expect(harness.coordinator.snapshot.chapterWait?.isLong == true)

        await harness.coordinator.pause()
        #expect(await opening.value == .gaveWay)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }
}
