import Foundation
import ListeningShared
import Synchronization
import Testing
@testable import BookLibrary

/// The three rules of `ReplacementSlots` (decision 121): a chapter never waits for a slot
/// that a less urgent one holds, no book holds two slots more than a book that waits and is
/// as urgent, and no book holds every slot while another book waits.
/// The work here stands for a rule's matching: it holds its turn, without burning a core,
/// until the test lets it end or its task is canceled. It keeps a thread of Swift's pool
/// meanwhile, as the matching does, so the tests run one at a time.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReplacementSlotsTests {
    /// What happened, in order, and how many turns ran at once at most.
    final class Record: Sendable {
        private struct State {
            var events: [String] = []
            var running = 0
            var mostRunning = 0
            var open: Set<String> = []
        }

        private let state = Mutex(State())

        var events: [String] { state.withLock { $0.events } }
        var mostRunning: Int { state.withLock { $0.mostRunning } }
        var running: Int { state.withLock { $0.running } }

        func count(_ event: String) -> Int { state.withLock { state in state.events.count { $0 == event } } }

        /// Lets the work called `name` end, now or when it next runs.
        func finish(_ name: String) {
            state.withLock { _ = $0.open.insert(name) }
        }

        /// The work of one chapter: runs until `finish(name)` and returns `name`, or until
        /// its task is canceled and returns nil, as a regex stopped inside a match does.
        func work(_ name: String) -> @Sendable () -> String? {
            {
                self.state.withLock { state in
                    state.events.append("start \(name)")
                    state.running += 1
                    state.mostRunning = max(state.mostRunning, state.running)
                }
                defer { self.state.withLock { $0.running -= 1 } }
                // A test that failed leaves no thread held for good.
                let lost = ContinuousClock.now + .seconds(30)
                while !self.state.withLock({ $0.open.contains(name) }) {
                    if Task.isCancelled || ContinuousClock.now > lost {
                        self.state.withLock { $0.events.append("stop \(name)") }
                        return nil
                    }
                    Thread.sleep(forTimeInterval: 0.001)
                }
                self.state.withLock { $0.events.append("end \(name)") }
                return name
            }
        }
    }

    static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<5_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// A chapter of `book` at `urgency`, run to its end in a task.
    static func chapter(
        _ name: String, book: String, _ urgency: ChapterUrgency, in slots: ReplacementSlots, _ record: Record
    ) -> (claim: Int, task: Task<String?, Never>) {
        let claim = slots.claim(bookID: book, urgency: urgency)
        let task = Task {
            let value = await slots.run(claim, priority: nil, record.work(name))
            slots.retire(claim)
            return value
        }
        return (claim, task)
    }

    // MARK: - Urgency

    /// One slot, held for good by a download's chapter. The page's chapter gets it at once;
    /// the download's is made again afterwards, from the start, and ends when it can.
    @Test func aLessUrgentChapterGivesItsOnlySlotToAMoreUrgentOne() async {
        let slots = ReplacementSlots(1)
        let record = Record()
        let download = Self.chapter("download", book: "a", .background, in: slots, record)
        await Self.waitUntil { record.count("start download") == 1 }

        record.finish("page")
        let page = Self.chapter("page", book: "b", .interactive, in: slots, record)
        #expect(await page.task.value == "page")
        // Stopped before the page's began: one turn at a time.
        #expect(record.events.prefix(4) == ["start download", "stop download", "start page", "end page"])
        #expect(record.mostRunning == 1)

        // The download's chapter runs again; nothing failed for it.
        await Self.waitUntil { record.count("start download") == 2 }
        record.finish("download")
        #expect(await download.task.value == "download")
        #expect(record.count("stop download") == 1)
        #expect(slots.load == (0, 0))
    }

    /// The same between the chapters of one book, and between the three urgencies.
    @Test func everyUrgencyGivesWayToTheNext() async {
        let slots = ReplacementSlots(1)
        let record = Record()
        let download = Self.chapter("download", book: "a", .background, in: slots, record)
        await Self.waitUntil { record.count("start download") == 1 }
        let ahead = Self.chapter("ahead", book: "a", .readAhead, in: slots, record)
        await Self.waitUntil { record.count("start ahead") == 1 }
        #expect(record.count("stop download") == 1)
        let page = Self.chapter("page", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start page") == 1 }
        #expect(record.count("stop ahead") == 1)

        // Back down, the more urgent first, whoever waited longer.
        record.finish("page")
        #expect(await page.task.value == "page")
        await Self.waitUntil { record.count("start ahead") == 2 }
        #expect(record.count("start download") == 1)
        record.finish("ahead")
        record.finish("download")
        #expect(await ahead.task.value == "ahead")
        #expect(await download.task.value == "download")
        #expect(record.mostRunning == 1)
    }

    /// A more urgent chapter does not take a slot from a less urgent one while one is free.
    @Test func nothingGivesWayWhileASlotIsFree() async {
        let slots = ReplacementSlots(2)
        let record = Record()
        let download = Self.chapter("download", book: "a", .background, in: slots, record)
        await Self.waitUntil { record.count("start download") == 1 }
        for index in 0..<20 {
            record.finish("page \(index)")
            #expect(await Self.chapter("page \(index)", book: "b", .interactive, in: slots, record).task.value != nil)
        }
        #expect(record.count("stop download") == 0)
        record.finish("download")
        #expect(await download.task.value == "download")
    }

    /// What a chapter that gave way is owed, and no more: with one slot, every more urgent
    /// chapter that comes while it holds it stops it; it is made as soon as none does.
    @Test func aChapterThatGaveWayIsMadeOnceNoMoreUrgentOneNeedsItsSlot() async {
        let slots = ReplacementSlots(1)
        let record = Record()
        let download = Self.chapter("download", book: "a", .background, in: slots, record)
        for index in 0..<10 {
            await Self.waitUntil { record.count("start download") == index + 1 }
            record.finish("page \(index)")
            #expect(await Self.chapter("page \(index)", book: "b", .interactive, in: slots, record).task.value != nil)
        }
        #expect(record.count("stop download") == 10)
        // The stream ended: it has the slot again and keeps it to its end.
        await Self.waitUntil { record.count("start download") == 11 }
        record.finish("download")
        #expect(await download.task.value == "download")
        #expect(record.count("end download") == 1)
        #expect(record.mostRunning == 1)
    }

    /// A chapter is as urgent as its requests are now: a download's chapter that the reader
    /// comes to wait for takes the slot of another download's, and one whose reader left
    /// gives it to what listening needs.
    @Test func aChangeOfUrgencyCounts() async {
        let slots = ReplacementSlots(1)
        let record = Record()
        let first = Self.chapter("first", book: "a", .background, in: slots, record)
        await Self.waitUntil { record.count("start first") == 1 }
        let second = Self.chapter("second", book: "b", .background, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 1 }
        #expect(record.count("stop first") == 0)

        slots.setUrgency(.interactive, of: second.claim)
        await Self.waitUntil { record.count("start second") == 1 }
        #expect(record.count("stop first") == 1)
        // The first waits again, now behind a chapter listening reads ahead.
        let ahead = Self.chapter("ahead", book: "c", .readAhead, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 2 }
        slots.setUrgency(.background, of: second.claim)
        await Self.waitUntil { record.count("start ahead") == 1 }
        #expect(record.count("stop second") == 1)

        for name in ["first", "second", "ahead"] { record.finish(name) }
        #expect(await first.task.value == "first")
        #expect(await second.task.value == "second")
        #expect(await ahead.task.value == "ahead")
        #expect(record.mostRunning == 1)
    }

    // MARK: - Books

    /// Two slots, both held for good by one book's chapters, as urgent as can be. Another
    /// book's chapter gets one of them at once: the one that began last gives way, and is
    /// made again when a slot is free.
    @Test func aBookGivesOneOfItsSlotsToABookThatHasNone() async {
        let slots = ReplacementSlots(2)
        let record = Record()
        let first = Self.chapter("a1", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start a1") == 1 }
        let second = Self.chapter("a2", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start a2") == 1 }

        let other = Self.chapter("b", book: "b", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start b") == 1 }
        #expect(record.events == ["start a1", "start a2", "stop a2", "start b"])

        // One each is fair, and nothing more gives way: not for the chapter that did,
        // which waits, and not for a third book's (as many books as slots, each with one).
        let third = Self.chapter("c", book: "c", .interactive, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 2 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(record.events.count == 4)

        // A slot comes free: the book that holds none has it first.
        record.finish("b")
        #expect(await other.task.value == "b")
        await Self.waitUntil { record.count("start c") == 1 }
        #expect(record.count("start a2") == 1)
        record.finish("c")
        #expect(await third.task.value == "c")
        await Self.waitUntil { record.count("start a2") == 2 }
        record.finish("a1")
        record.finish("a2")
        #expect(await first.task.value == "a1")
        #expect(await second.task.value == "a2")
        #expect(record.count("stop a1") == 0)
        #expect(record.count("stop a2") == 1)
        #expect(record.mostRunning == 2)
    }

    /// Two slots, both held for good by the chapters one book's reader waits for. Another
    /// book's download gets one of them all the same (release review: it would else stand
    /// still for as long as that reader stays open), and keeps it: the chapter that gave
    /// way is more urgent, but taking the slot back would only have the two stop each
    /// other by turns.
    @Test func aBookNeverHoldsEverySlotWhileAnotherBookWaits() async {
        let slots = ReplacementSlots(2)
        let record = Record()
        let first = Self.chapter("a1", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start a1") == 1 }
        let second = Self.chapter("a2", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start a2") == 1 }

        let download = Self.chapter("download", book: "b", .background, in: slots, record)
        await Self.waitUntil { record.count("start download") == 1 }
        #expect(record.events == ["start a1", "start a2", "stop a2", "start download"])
        // The page's second chapter waits, and a third with it; nothing more gives way.
        let third = Self.chapter("a3", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 2 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(record.events.count == 4)
        #expect(slots.load == (2, 2))

        // The download's chapter is made: the slot is the first book's again.
        record.finish("download")
        #expect(await download.task.value == "download")
        await Self.waitUntil { record.count("start a2") == 2 }
        for name in ["a1", "a2", "a3"] { record.finish(name) }
        #expect(await first.task.value == "a1")
        #expect(await second.task.value == "a2")
        #expect(await third.task.value == "a3")
        #expect(record.count("stop download") == 0)
        #expect(record.count("stop a1") == 0)
        #expect(record.mostRunning == 2)
        #expect(slots.load == (0, 0))
    }

    /// A slot that comes free does not go to the book that holds all the others while
    /// another book waits, however urgent the one's chapter and however little the other's.
    @Test func aFreeSlotDoesNotMakeABookHoldThemAll() async {
        let slots = ReplacementSlots(2)
        let record = Record()
        let page = Self.chapter("a1", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start a1") == 1 }
        let other = Self.chapter("c", book: "c", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start c") == 1 }
        let next = Self.chapter("a2", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 1 }
        let download = Self.chapter("download", book: "b", .background, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 2 }

        record.finish("c")
        #expect(await other.task.value == "c")
        await Self.waitUntil { record.count("start download") == 1 }
        #expect(record.count("start a2") == 0)
        for name in ["a1", "a2", "download"] { record.finish(name) }
        #expect(await page.task.value == "a1")
        #expect(await next.task.value == "a2")
        #expect(await download.task.value == "download")
        #expect(!record.events.contains { $0.hasPrefix("stop") })
    }

    /// Rule 3 is about a book that would hold every slot, and about nothing else: a page
    /// still takes a download's slot when its book holds none, and when the other slot is
    /// a third book's.
    @Test func aPageStillTakesADownloadsSlotWhenItsBookHoldsNoOther() async {
        let slots = ReplacementSlots(2)
        let record = Record()
        let first = Self.chapter("d1", book: "a", .background, in: slots, record)
        await Self.waitUntil { record.count("start d1") == 1 }
        let second = Self.chapter("d2", book: "c", .background, in: slots, record)
        await Self.waitUntil { record.count("start d2") == 1 }

        record.finish("page")
        let page = Self.chapter("page", book: "b", .interactive, in: slots, record)
        #expect(await page.task.value == "page")
        #expect(record.count("stop d1") + record.count("stop d2") == 1)
        for name in ["d1", "d2"] { record.finish(name) }
        #expect(await first.task.value == "d1")
        #expect(await second.task.value == "d2")
        #expect(slots.load == (0, 0))
    }

    /// A free slot goes to the book that holds the fewest, before the one that waited
    /// longest: a book with a slot does not get the second while another book waits.
    @Test func aFreeSlotGoesToTheBookThatHoldsFewest() async {
        let slots = ReplacementSlots(2)
        let record = Record()
        let a1 = Self.chapter("a1", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start a1") == 1 }
        let c1 = Self.chapter("c1", book: "c", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start c1") == 1 }
        let a2 = Self.chapter("a2", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 1 }
        let b1 = Self.chapter("b1", book: "b", .interactive, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 2 }

        record.finish("c1")
        #expect(await c1.task.value == "c1")
        await Self.waitUntil { record.count("start b1") == 1 }
        #expect(record.count("start a2") == 0)
        for name in ["a1", "a2", "b1"] { record.finish(name) }
        #expect(await a1.task.value == "a1")
        #expect(await a2.task.value == "a2")
        #expect(await b1.task.value == "b1")
        // Nothing had to give way for it.
        #expect(!record.events.contains { $0.hasPrefix("stop") })
    }

    /// The limit, stated in `ReplacementSlots`: with one slot, a chapter that is as urgent
    /// as the one holding it waits, as it did before; it has the slot when the other ends
    /// or is no longer waited for.
    @Test func withOneSlotAChapterAsUrgentWaits() async {
        let slots = ReplacementSlots(1)
        let record = Record()
        let first = Self.chapter("a", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start a") == 1 }
        record.finish("b")
        let second = Self.chapter("b", book: "b", .interactive, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 1 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(record.events == ["start a"])

        // Nobody waits for the first any more.
        first.task.cancel()
        #expect(await first.task.value == nil)
        #expect(await second.task.value == "b")
    }

    // MARK: - Leaving

    /// A chapter nobody waits for any more leaves the queue at once and gives its slot
    /// back when its matching has stopped; a claim retired while it waits ends its wait.
    @Test func aCanceledChapterLeavesTheQueueAndItsSlot() async {
        let slots = ReplacementSlots(1)
        let record = Record()
        let holding = Self.chapter("holding", book: "a", .interactive, in: slots, record)
        await Self.waitUntil { record.count("start holding") == 1 }
        let waiting = Self.chapter("waiting", book: "b", .interactive, in: slots, record)
        let retired = Self.chapter("retired", book: "c", .interactive, in: slots, record)
        await Self.waitUntil { slots.load.waiting == 2 }

        waiting.task.cancel()
        #expect(await waiting.task.value == nil)
        slots.retire(retired.claim)
        #expect(await retired.task.value == nil)
        #expect(slots.load == (1, 0))
        holding.task.cancel()
        #expect(await holding.task.value == nil)
        #expect(slots.load == (0, 0))
        #expect(record.events == ["start holding", "stop holding"])

        // A task canceled before it asks takes nothing.
        let late = slots.claim(bookID: "d", urgency: .interactive)
        let asked = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await slots.run(late, priority: nil, record.work("late"))
        }
        #expect(await asked.value == nil)
        #expect(record.count("start late") == 0)
    }

    /// Many chapters of several books and every urgency, each ending by itself: all are
    /// made, each exactly once to its end, and never more at once than there are slots,
    /// which is what leaves the library's actor a thread.
    @Test(arguments: [1, 2, 3]) func neverMoreTurnsThanSlots(count: Int) async {
        let slots = ReplacementSlots(count)
        let record = Record()
        var chapters: [(name: String, task: Task<String?, Never>)] = []
        for index in 0..<60 {
            let name = "chapter \(index)"
            let urgency = ChapterUrgency.allCases[index % 3]
            chapters.append((name, Self.chapter(name, book: "book \(index % 4)", urgency, in: slots, record).task))
            if index % 7 == 0 { try? await Task.sleep(for: .milliseconds(3)) }
        }
        // Each needs a moment in its slot, so that some are found holding one.
        let finishing = Task {
            for chapter in chapters {
                try? await Task.sleep(for: .milliseconds(2))
                record.finish(chapter.name)
            }
        }
        for chapter in chapters {
            #expect(await chapter.task.value == chapter.name)
            #expect(record.count("end \(chapter.name)") == 1)
        }
        await finishing.value
        #expect(record.mostRunning <= count)
        #expect(slots.load == (0, 0))
    }

    /// The same with what the app does besides: requests that leave, and chapters whose
    /// urgency changes while they hold or wait. Every chapter still waited for is made,
    /// and no slot or place in the queue is left behind.
    @Test(arguments: [1, 2, 3]) func leavingAndChangingUrgencyLoseNothing(count: Int) async {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let slots = ReplacementSlots(count)
            let record = Record()
            var chapters: [(name: String, claim: Int, task: Task<String?, Never>, leaves: Bool)] = []
            for index in 0..<30 {
                let name = "chapter \(index)"
                let urgency = ChapterUrgency.allCases.randomElement(using: &generator)!
                let book = "book \(Int.random(in: 0..<3, using: &generator))"
                let chapter = Self.chapter(name, book: book, urgency, in: slots, record)
                chapters.append((name, chapter.claim, chapter.task, Int.random(in: 0..<5, using: &generator) == 0))
                if index % 5 == 0 { try? await Task.sleep(for: .milliseconds(1)) }
            }
            for chapter in chapters {
                switch Int.random(in: 0..<3, using: &generator) {
                case 0: slots.setUrgency(ChapterUrgency.allCases.randomElement(using: &generator)!, of: chapter.claim)
                case 1 where chapter.leaves: chapter.task.cancel()
                default: break
                }
                if !chapter.leaves { record.finish(chapter.name) }
            }
            // The ones that leave end no other way, and hold what the others wait for.
            for chapter in chapters where chapter.leaves { chapter.task.cancel() }
            for chapter in chapters {
                if chapter.leaves {
                    #expect(await chapter.task.value == nil)
                } else {
                    #expect(await chapter.task.value == chapter.name)
                }
            }
            #expect(record.mostRunning <= count)
            #expect(slots.load == (0, 0))
        }
    }
}
