import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import ListeningScheduler

/// PLAN 7: a memory target under 50 MB when suspended. What the scheduler keeps of the
/// chapters it has read is bounded, however much of a long book one session goes through.
@Suite struct ChapterPlansTests {
    @Test func onlyTheChaptersUsedLastAreKept() async throws {
        let chapterCount = 4 * ChapterPlans.capacity
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: chapterCount, repeats: 1))
        defer { harness.removeFiles() }
        await harness.start()
        for chapter in 0..<chapterCount {
            await harness.listen(
                .waitingForNetwork(since: harness.clock.now()), at: 0, chapter: chapter, generation: UInt64(chapter + 1))
            #expect(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: chapter)) != nil)
        }
        let plans = await harness.scheduler.plans
        #expect(plans.sentences.count <= ChapterPlans.capacity)
        #expect(plans.audio.count <= ChapterPlans.capacity)
        let last = ChapterKey(bookID: TestBook.id, chapterIndex: chapterCount - 1)
        #expect(plans.sentences.keys.contains { $0.chapter == last })

        // A chapter dropped long ago is read again when asked for.
        let first = await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0))
        #expect(first?.sentences.isEmpty == false)
    }
}
