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
        // chapter still being read.
        #expect(await !harness.scheduler.isPlanning)
        #expect(harness.requests.isEmpty)
        #expect(harness.text.heldChapterCalls == 1)
        #expect(await harness.scheduler.chapterReads.count == 1)

        // Later passes do not wait for it at all, nor read it a second time.
        let clock = ContinuousClock()
        let before = clock.now
        for _ in 0..<50 { await harness.scheduler.runPass() }
        #expect(clock.now - before < .seconds(5))
        #expect(harness.text.heldChapterCalls == 1)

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
        #expect(harness.text.heldChapterCalls == 1)

        await harness.scheduler.update(.idle)
        await harness.settle()
        await Self.waitUntil { harness.text.heldChapterCalls == 0 }
        #expect(harness.text.heldChapterCalls == 0)
        #expect(await harness.scheduler.chapterReads.isEmpty)
        #expect(harness.requests.isEmpty)
    }
}
