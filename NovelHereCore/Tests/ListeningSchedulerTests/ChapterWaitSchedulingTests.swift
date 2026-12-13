import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import ListeningScheduler

/// A chapter waits for its book's text replacements without a time limit (decision 121), and
/// planning is one pass at a time for every book: a chapter that does not come must not
/// hold the pass, is planned when it comes, and is let go when nobody plans it any more.
@Suite struct ChapterWaitSchedulingTests {
    private static let grace = Duration.milliseconds(20)

    /// A harness whose book's chapters do not come, with the listener at its start.
    private static func waiting() async throws -> SchedulerHarness {
        let harness = try SchedulerHarness()
        await harness.scheduler.setChapterReadGrace(grace)
        harness.text.holdChapters(ofBook: TestBook.id)
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        return harness
    }

    private static func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<2_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test(.timeLimit(.minutes(1))) func aChapterThatDoesNotComeDoesNotHoldPlanning() async throws {
        let harness = try await Self.waiting()
        defer { harness.removeFiles() }
        // The pass went on without the chapter: it ended, with nothing bought and the
        // chapter still being read (the read, and beside it the request that says
        // listening waits for it).
        #expect(await !harness.scheduler.isPlanning)
        #expect(harness.requests.isEmpty)
        #expect(harness.text.heldChapterUrgencies == [.background, .readAhead])
        #expect(await harness.scheduler.chapterReads.count == 1)

        // Later passes do not wait for it at all, nor read it a second time.
        let clock = ContinuousClock()
        let before = clock.now
        for _ in 0..<50 { await harness.scheduler.runPass() }
        #expect(clock.now - before < .seconds(5))
        #expect(harness.text.heldChapterCalls == 2)

        // The chapter comes: a pass follows by itself and buys its first sentences.
        harness.text.releaseChapters(ofBook: TestBook.id)
        await Self.waitUntil { harness.requests.count == 1 }
        await harness.settle()
        #expect(harness.requests.count == 1)
        #expect(await harness.piece(of: 0)?.range == 0..<2)
        #expect(await harness.scheduler.chapterReads.isEmpty)
        #expect(await harness.scheduler.readChapters.isEmpty)
    }

    /// The book is no longer planned (forgotten: deleted, or its listening ended): the next
    /// pass does not ask for the chapter, and its read is canceled, which is what lets the
    /// library stop matching for it.
    @Test(.timeLimit(.minutes(1))) func aChapterNoLongerPlannedIsLetGo() async throws {
        let harness = try await Self.waiting()
        defer { harness.removeFiles() }
        #expect(harness.text.heldChapterCalls == 2)

        await harness.scheduler.update(.idle)
        await harness.settle()
        await Self.waitUntil { harness.text.heldChapterCalls == 0 }
        #expect(harness.text.heldChapterCalls == 0)
        #expect(await harness.scheduler.chapterReads.isEmpty)
        #expect(harness.requests.isEmpty)
    }

    /// The listener pauses, or stops with the book still open (the release check: a core
    /// stayed busy while paused and after Stop): planning wants no chapter of it any more,
    /// and the read is canceled.
    @Test(.timeLimit(.minutes(1)), arguments: [ListeningActivity.paused, .idle])
    func aChapterIsLetGoWhenTheListenerPausesOrStops(_ activity: ListeningActivity) async throws {
        let harness = try await Self.waiting()
        defer { harness.removeFiles() }
        #expect(harness.text.heldChapterCalls == 2)

        await harness.listen(activity, at: 0, rate: 1.5)
        await harness.settle()
        await Self.waitUntil { harness.text.heldChapterCalls == 0 }
        #expect(harness.text.heldChapterCalls == 0)
        #expect(await harness.scheduler.chapterReads.isEmpty)
    }

    /// The pause arrives while the pass that asked for the chapter still waits for it: the
    /// round that follows the new demand asks for nothing, and what the round before it
    /// asked for does not keep the read (it did, and while paused no later pass came to
    /// end it).
    @Test(.timeLimit(.minutes(1))) func aChapterAskedForBeforeAPauseInTheSamePassIsLetGo() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        // Long enough that the pause below arrives inside it on a loaded host too.
        await harness.scheduler.setChapterReadGrace(.seconds(3))
        harness.text.holdChapters(ofBook: TestBook.id)
        await harness.start()
        let since = harness.clock.now()
        // The pass that reads the chapter is the demand's, or the one after the path report.
        let listening = Task { await harness.listen(.waitingForNetwork(since: since), at: 0, rate: 1.5) }
        for _ in 0..<60 where harness.text.heldChapterCalls == 0 { try await Task.sleep(for: .milliseconds(5)) }
        var advancing: Task<Void, Never>?
        if harness.text.heldChapterCalls == 0 {
            await listening.value
            advancing = Task { await harness.advance(by: 0.6) }
            await Self.waitUntil { harness.text.heldChapterCalls > 0 }
        }
        #expect(await harness.scheduler.isPlanning)
        await harness.listen(.paused, at: 0, rate: 1.5)
        await listening.value
        await advancing?.value
        // The pass has ended (past the grace), and no other follows by itself: the read
        // is let go with nothing else done.
        #expect(await !harness.scheduler.isPlanning)
        await Self.waitUntil { harness.text.heldChapterCalls == 0 }
        #expect(harness.text.heldChapterCalls == 0)
        #expect(await harness.scheduler.chapterReads.isEmpty)
    }

    /// Paused at a new place, the buffer level is measured, which reads the chapter: it is
    /// waited for, for the grace, and then let go. Nothing is planned with it while paused,
    /// and it was read for as long as the pause.
    @Test(.timeLimit(.minutes(1))) func theBufferLevelMeasuredWhilePausedKeepsNoRead() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.scheduler.setChapterReadGrace(Self.grace)
        await harness.start()
        await harness.advance(by: 0.6)
        harness.text.holdChapters(ofBook: TestBook.id)
        // One pass, and no other after it.
        await harness.listen(.paused, at: 0, rate: 1.5)
        #expect(!harness.text.leftChapterUrgencies.isEmpty || harness.text.heldChapterCalls > 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.text.heldChapterCalls == 0)
        #expect(await harness.scheduler.chapterReads.isEmpty)
    }

    /// The coordinator asks for a chapter's audio outside a pass (`chapterAudio(for:)`): the
    /// answer waits for the chapter, for the grace, and the read does not outlast it when
    /// no pass plans with the chapter (it did until the pass after next, which while
    /// paused may never come).
    @Test(.timeLimit(.minutes(1))) func aChapterAskedForOutsidePlanningKeepsNoRead() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.scheduler.setChapterReadGrace(Self.grace)
        await harness.start()
        await harness.listen(.paused, at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        await harness.settle()
        #expect(await harness.scheduler.chapterReads.isEmpty)

        harness.text.holdChapters(ofBook: TestBook.id)
        let audio = await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 3))
        #expect(audio == nil)
        #expect(!harness.text.leftChapterUrgencies.isEmpty || harness.text.heldChapterCalls > 0)
        try await Task.sleep(for: .milliseconds(200))
        await harness.settle()
        #expect(harness.text.heldChapterCalls == 0)
        #expect(await harness.scheduler.chapterReads.isEmpty)
    }

    /// A read started for an ask outside planning ends, or outlasts its grace, in a task
    /// that carries that ask's mark (`ChapterAsk.isPlanned` is a task-local, and the read's
    /// tasks inherit it). The pass it asks for plans all the same: it keeps the chapters it
    /// plans with (review: it kept none, and canceled every chapter being read, a
    /// download's that had been matching for a minute included).
    @Test(.timeLimit(.minutes(1))) func aPassAskedForByAnUnplannedReadKeepsWhatItPlansWith() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.scheduler.setChapterReadGrace(Self.grace)
        await harness.start()
        await harness.advance(by: 0.6)
        let end = try await harness.position(after: 40)
        harness.text.holdChapters(ofBook: TestBook.id)

        // A download's chapter, overdue and kept by the passes that plan with it.
        await harness.setDownload(harness.downloadDemand(end: end))
        await Self.waitUntil { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: Self.grace * 3)
        await harness.settle()
        #expect(harness.text.heldChapterUrgencies == [.background])
        #expect(harness.text.leftChapterUrgencies.isEmpty)

        // Another chapter is asked for outside planning: its read outlasts the grace and
        // asks for a pass, which lets go of that read and of nothing else.
        let audio = await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 3))
        #expect(audio == nil)
        // (Its read, and the request beside it that said how urgent the ask was.)
        await Self.waitUntil { harness.text.leftChapterUrgencies.count == 2 }
        await harness.settle()
        #expect(harness.text.leftChapterUrgencies.sorted() == [.background, .readAhead])
        #expect(harness.text.heldChapterUrgencies == [.background])
        #expect(await harness.scheduler.chapterReads.keys.map(\.chapterIndex) == [0])
    }

    /// The scheduler says who waits for each chapter it reads (`ChapterUrgency`), which is
    /// what lets the library give a download's chapter's place to the one listening needs:
    /// a download reads as `.background`, listening as `.readAhead`. The read itself always
    /// asks as the download does, and listening's need is a second request beside it (not
    /// read twice into the plans), which ends when listening has gone elsewhere.
    ///
    /// The read is never ended to make it less urgent (release review): the library gives
    /// up a chapter whose last request left, and a rule that takes a minute would start
    /// over at every such change.
    @Test(.timeLimit(.minutes(1))) func aDownloadReadsBehindListening() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.scheduler.setChapterReadGrace(Self.grace)
        await harness.start()
        let end = try await harness.position(after: 40)
        harness.text.holdChapters(ofBook: TestBook.id)

        await harness.setDownload(harness.downloadDemand(end: end))
        await Self.waitUntil { harness.text.heldChapterCalls == 1 }
        #expect(harness.text.heldChapterUrgencies == [.background])
        // Overdue, and asked for by every pass: still one read, still the download's.
        try await Task.sleep(for: Self.grace * 3)
        for _ in 0..<5 { await harness.scheduler.runPass() }
        #expect(harness.text.heldChapterUrgencies == [.background])

        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await Self.waitUntil { harness.text.heldChapterCalls == 2 }
        #expect(harness.text.heldChapterUrgencies == [.background, .readAhead])
        for _ in 0..<5 { await harness.scheduler.runPass() }
        #expect(harness.text.heldChapterUrgencies == [.background, .readAhead])
        #expect(await harness.scheduler.chapterReads.count == 1)

        // Listening ends: the download still wants the chapter, as a download.
        await harness.scheduler.update(.idle)
        await Self.waitUntil { harness.text.heldChapterCalls == 1 }
        #expect(harness.text.heldChapterUrgencies == [.background])

        #expect(harness.text.leftChapterUrgencies == [.readAhead])

        // And the other way: a chapter listening was reading that only the download wants
        // now goes on being read, as the download's. The request that reads it never left.
        await harness.setDownload(nil)
        await Self.waitUntil { harness.text.heldChapterCalls == 0 }
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await Self.waitUntil { harness.text.heldChapterCalls == 2 }
        #expect(harness.text.heldChapterUrgencies == [.background, .readAhead])
        try await Task.sleep(for: Self.grace * 3)
        let leftBefore = harness.text.leftChapterUrgencies
        await harness.setDownload(harness.downloadDemand(end: end))
        await harness.scheduler.update(.idle)
        await Self.waitUntil { harness.text.heldChapterUrgencies == [.background] }
        #expect(harness.text.heldChapterUrgencies == [.background])
        #expect(harness.text.leftChapterUrgencies == leftBefore + [.readAhead])
        #expect(await harness.scheduler.chapterReads.count == 1)

        await harness.setDownload(nil)
        await Self.waitUntil { harness.text.heldChapterCalls == 0 }
        #expect(await harness.scheduler.chapterReads.isEmpty)
    }

    /// A download whose next chapter is still being made says so once the wait has lasted
    /// the grace (release review: it looked as if it ran, with nothing to show that a rule
    /// of its book was what it waited for), and runs again when the chapter is there.
    /// Nothing is given up for it: rules have no time limit.
    @Test(.timeLimit(.minutes(1))) func aDownloadSaysThatItWaitsForReplacements() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.scheduler.setChapterReadGrace(Self.grace)
        await harness.start()
        await recorder.start(harness.scheduler)
        let end = try await harness.position(after: 40)
        harness.text.holdChapters(ofBook: TestBook.id)

        await harness.setDownload(harness.downloadDemand(end: end))
        await Self.waitUntil { recorder.lastWait == .replacements }
        #expect(recorder.lastWait == .replacements)
        // Said once, however many passes find it so, and the chapter is still read.
        let told = recorder.events.count
        for _ in 0..<5 { await harness.scheduler.runPass() }
        #expect(recorder.events.count == told)
        #expect(harness.text.heldChapterUrgencies == [.background])
        #expect(harness.requests.isEmpty)

        harness.text.releaseChapters(ofBook: TestBook.id)
        await Self.waitUntil { !harness.requests.isEmpty }
        await harness.settle()
        #expect(!harness.requests.isEmpty)
        #expect(recorder.lastWait == nil)
        #expect(harness.text.leftChapterUrgencies.isEmpty)
    }

    /// A download's chapter that takes long is not given up while the scheduler only waits
    /// for its new path monitor's first report (a Play, the foreground, the end of a
    /// suspension make one): the download's step asks for nothing in that moment, and the
    /// pass's last round used to end the read for that, so a rule that is slow but ends
    /// started the chapter over at each of them. The pass that follows the report decides.
    @Test(.timeLimit(.minutes(1))) func aDownloadsChapterIsKeptWhileThePathReportIsAwaited() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.scheduler.setChapterReadGrace(Self.grace)
        await harness.start()
        await recorder.start(harness.scheduler)
        let end = try await harness.position(after: 40)
        harness.text.holdChapters(ofBook: TestBook.id)
        await harness.setDownload(harness.downloadDemand(end: end))
        await Self.waitUntil { recorder.lastWait == .replacements }
        #expect(harness.text.heldChapterUrgencies == [.background])

        await harness.scheduler.trigger(.enteredForeground)
        for _ in 0..<3 { await harness.scheduler.runPass() }
        #expect(harness.text.heldChapterUrgencies == [.background])
        #expect(harness.text.leftChapterUrgencies.isEmpty)

        harness.text.releaseChapters(ofBook: TestBook.id)
        await harness.settle()
    }
}
