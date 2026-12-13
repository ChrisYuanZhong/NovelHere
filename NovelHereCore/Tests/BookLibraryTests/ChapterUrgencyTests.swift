import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import BookLibrary

/// Decision 121, the release review's finding: the chapters that a rule holds up are made a
/// few at a time, by every book together, and a rule has no time limit. A download's
/// chapter under a rule that does not end, asked for again and again, must not keep the
/// chapter a person waits for from being made, in another book or the same, and the
/// runaway chapters of one book must not keep every slot from the others
/// (`ReplacementSlots`, `ChapterUrgency`). The slot counts are injected; each test burns a
/// core only for the moments it takes.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ChapterUrgencyTests {
    typealias Prepared = PreparedChapterFlightTests

    /// A second chapter that the runaway patterns do not get through, after the first
    /// (chapter 3): chapter 4.
    static let secondSlowChapter = "\n\n第四章 残夜\n" + String(repeating: "a", count: 60) + "?\n母亲和老槐树都醒了。"

    static func slowBook(_ fixture: LibraryFixture) async throws -> BookRecord {
        try await ShownChapterTests.sampleBook(
            fixture, text: SampleText.simplified + ShownChapterTests.slowChapter + secondSlowChapter)
    }

    /// Another book with the same two chapters.
    static func otherSlowBook(_ fixture: LibraryFixture) async throws -> BookRecord {
        let text = SampleText.simplified.replacingOccurrences(of: "井早已干了", with: "井早已枯了")
            + ShownChapterTests.slowChapter + secondSlowChapter
        return try await fixture.importNew(try fixture.write(try SampleText.data(text, .utf8), named: "other-slow.txt"))
    }

    static func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<5_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: - Pronunciations

    /// The audited case, with the one preparation slot of a six-core iPhone before this
    /// fix. Book A has a runaway "Read As" regex and a download that keeps asking for its
    /// chapter, so the chapter always has a request waiting and held the slot for good.
    /// Book B's chapter, under a harmless regex of its own, is what playback opens: it is
    /// prepared at once. The download's chapter is still waited for, was not failed, and
    /// is prepared when its rule is put right.
    @Test func aDownloadsRunawayChapterGivesItsSlotToWhatPlaybackOpens() async throws {
        let fixture = try LibraryFixture(concurrentPreparations: 1)
        let book = try await Prepared.slowBook(fixture)
        let other = try await ShownChapterTests.otherBook(fixture)
        var slow = Prepared.pronunciation(Prepared.runawayPattern, "y", bookID: book.id, isRegex: true)
        let fine = Prepared.pronunciation("老(槐)树", "老$1木", bookID: other.id, isRegex: true)
        fixture.rules.set([slow, fine])
        let library = fixture.library

        let download = Task { try await library.chapter(bookID: book.id, index: 3, urgency: .background) }
        await Self.waitUntil { library.preparationSlots.load.held == 1 }
        // Time for the expression to be deep in its sixty a's.
        try await Task.sleep(for: .milliseconds(100))
        let flight = try #require(await library.preparing[Prepared.key(book, 3)]?.id)

        let clock = ContinuousClock()
        let asked = clock.now
        // Three chapters, one after the other, as listening moves through the book.
        for index in 0..<3 {
            let chapter = try await library.chapter(bookID: other.id, index: index, urgency: .interactive)
            #expect(chapter.bookID == other.id)
            if index == 1 { #expect(Prepared.ttsText(chapter).contains("老槐木")) }
        }
        #expect(clock.now - asked < .seconds(5))
        print("decision 121: three chapters of another book were prepared \(clock.now - asked) after asked, past a download's runaway chapter")

        // The download's chapter is the same flight, with its request waiting, and has
        // the slot again.
        #expect(await library.preparing[Prepared.key(book, 3)]?.id == flight)
        #expect(await library.preparing[Prepared.key(book, 3)]?.waiters.count == 1)
        await Self.waitUntil { library.preparationSlots.load.held == 1 }
        #expect(library.preparationSlots.load == (1, 0))

        // Put right: prepared, under the new rules and in full.
        slow.isEnabled = false
        fixture.rules.set([slow, fine])
        await library.rulesChanged(bookID: nil)
        let chapter = try await download.value
        #expect(Prepared.ttsText(chapter).contains(String(repeating: "a", count: 60)))
        #expect(chapter.text == (try await library.storedContent(bookID: book.id, index: 3)).text)
        #expect(await library.preparing.isEmpty)
        // A flight that gave way gives its slot back only when its matching has stopped.
        await Self.waitUntil { library.preparationSlots.load == (0, 0) }
        #expect(library.preparationSlots.load == (0, 0))
    }

    /// A chapter that gave way is made when its turn comes, by itself. A download's chapter
    /// holds the only slot under a rule that does not end, and gives it to the listener's
    /// chapter of another book, whose rule does not end either. The download's rule is put
    /// right, to an expression that is done in a moment: its chapter still needs a slot,
    /// and less urgent, takes none from the listener's. It is made when the listener
    /// leaves, for the request that waited all along.
    @Test func aChapterThatGaveWayIsPreparedWhenTheSlotIsFreeAgain() async throws {
        let fixture = try LibraryFixture(concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        let other = try await Self.otherSlowBook(fixture)
        let held = Prepared.pronunciation(Prepared.runawayPattern, "y", bookID: book.id, isRegex: true)
        fixture.rules.set([held, Prepared.pronunciation(Prepared.runawayPattern, "y", bookID: other.id, isRegex: true)])
        let library = fixture.library
        let slots = library.preparationSlots

        let download = Task { try await library.chapter(bookID: other.id, index: 3, urgency: .background) }
        await Self.waitUntil { slots.heldBooks == [other.id] }
        // Time for the expression to be deep in its sixty a's.
        try await Task.sleep(for: .milliseconds(50))
        let listening = Task { try await library.chapter(bookID: book.id, index: 3, urgency: .interactive) }
        // The download's chapter gave way: the slot is the listener's, and it waits.
        await Self.waitUntil { slots.heldBooks == [book.id] && slots.load == (1, 1) }
        #expect(slots.heldBooks == [book.id])
        #expect(slots.load == (1, 1))
        #expect(await library.preparing[Prepared.key(other, 3)]?.waiters.count == 1)

        fixture.rules.set([held, Prepared.pronunciation("老(槐)树", "老$1木", bookID: other.id, isRegex: true)])
        await library.rulesChanged(bookID: nil)
        // It waits for the slot the listener's chapter keeps.
        await Self.waitUntil { slots.heldBooks == [book.id] && slots.load == (1, 1) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(slots.heldBooks == [book.id])
        #expect(slots.load == (1, 1))
        #expect(await library.preparing[Prepared.key(other, 3)]?.waiters.count == 1)

        listening.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await listening.value }
        let chapter = try await download.value
        #expect(Prepared.ttsText(chapter).contains("老槐木"))
        #expect(Prepared.ttsText(chapter).contains(String(repeating: "a", count: 60)))
        // A flight that gave way gives its slot back only when its matching has stopped.
        await Self.waitUntil { slots.load == (0, 0) }
        #expect(slots.load == (0, 0))
    }

    /// A chapter is as urgent as the most urgent request waiting for it: the chapter a
    /// download asked for is the listener's once playback reaches it, and takes the slot
    /// from another book's download; when the listener leaves it is the download's again,
    /// and keeps the slot it has (as urgent as the other, it gives none up).
    @Test func aChapterIsAsUrgentAsItsMostUrgentRequest() async throws {
        let fixture = try LibraryFixture(concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        let other = try await Self.otherSlowBook(fixture)
        fixture.rules.set([
            Prepared.pronunciation(Prepared.runawayPattern, "y", bookID: book.id, isRegex: true),
            Prepared.pronunciation(Prepared.runawayPattern, "y", bookID: other.id, isRegex: true),
        ])
        let library = fixture.library
        let slots = library.preparationSlots

        let first = Task { try await library.chapter(bookID: book.id, index: 3, urgency: .background) }
        await Self.waitUntil { slots.heldBooks == [book.id] }
        let second = Task { try await library.chapter(bookID: other.id, index: 3, urgency: .background) }
        await Self.waitUntil { slots.load.waiting == 1 }
        #expect(await library.preparing[Prepared.key(other, 3)]?.urgency == .background)
        // As urgent as the first, the second takes nothing from it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(slots.heldBooks == [book.id])
        #expect(slots.load == (1, 1))

        // Playback reaches the second download's chapter.
        let listening = Task { try await library.chapter(bookID: other.id, index: 3, urgency: .interactive) }
        await Self.waitUntil { await library.preparing[Prepared.key(other, 3)]?.waiters.count == 2 }
        #expect(await library.preparing[Prepared.key(other, 3)]?.urgency == .interactive)
        // The first gave way: the slot is the second's, and the first waits.
        await Self.waitUntil { slots.heldBooks == [other.id] && slots.load == (1, 1) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(slots.heldBooks == [other.id])
        #expect(slots.load == (1, 1))
        #expect(await library.preparing[Prepared.key(book, 3)]?.waiters.count == 1)

        listening.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await listening.value }
        #expect(await library.preparing[Prepared.key(other, 3)]?.urgency == .background)
        try await Task.sleep(for: .milliseconds(50))
        #expect(slots.heldBooks == [other.id])
        for request in [first, second] {
            request.cancel()
            await #expect(throws: BookTextError.replacementsUnfinished) { try await request.value }
        }
        await Self.waitUntil { slots.load == (0, 0) }
        #expect(slots.load == (0, 0))
    }

    /// Never stale, never part of a chapter: a chapter that gave way while its book's rule
    /// was changed is prepared under the new rules, here at once, since without the regex
    /// it needs no slot, while the slot is still held by the chapter it gave way to.
    @Test func aChapterThatGaveWayIsPreparedUnderTheRulesInEffect() async throws {
        let fixture = try LibraryFixture(concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        let other = try await Self.otherSlowBook(fixture)
        let slow = Prepared.pronunciation(Prepared.runawayPattern, "y", bookID: book.id, isRegex: true)
        let held = Prepared.pronunciation(Prepared.runawayPattern, "y", bookID: other.id, isRegex: true)
        fixture.rules.set([slow, held])
        let library = fixture.library
        let slots = library.preparationSlots

        let download = Task { try await library.chapter(bookID: book.id, index: 3, urgency: .background) }
        await Self.waitUntil { slots.heldBooks == [book.id] }
        try await Task.sleep(for: .milliseconds(50))
        let listening = Task { try await library.chapter(bookID: other.id, index: 3, urgency: .interactive) }
        // The download's chapter gave way: the slot is the listener's, and it waits.
        await Self.waitUntil { slots.heldBooks == [other.id] && slots.load == (1, 1) }
        #expect(slots.heldBooks == [other.id])
        #expect(slots.load == (1, 1))

        fixture.rules.set([Prepared.pronunciation("母亲", "妈妈", bookID: book.id), held])
        await library.rulesChanged(bookID: nil)
        let chapter = try await download.value
        #expect(Prepared.ttsText(chapter).contains("妈妈"))
        #expect(Prepared.ttsText(chapter).contains(String(repeating: "a", count: 60)))
        #expect(slots.heldBooks == [other.id])
        #expect(slots.load == (1, 0))

        listening.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await listening.value }
    }

    // MARK: - Text rules

    /// The same for text rules and the reader's page, with one slot: a download reads a
    /// chapter of book A, whose text rule does not end. The page of book B, the page of
    /// another chapter of book A's own, and a search of B are served; the download's
    /// chapter waits on, and comes with the rule that replaced the runaway one.
    @Test func aDownloadsRunawayTextRuleGivesItsSlotToTheReadersPage() async throws {
        let fixture = try LibraryFixture(concurrentReplacements: 1, concurrentPreparations: 1)
        let book = try await Prepared.slowBook(fixture)
        let other = try await ShownChapterTests.otherBook(fixture)
        // Does not end on the sixty a's of chapter 3, and is done at once elsewhere.
        let slow = ShownChapterTests.textRule(ShownChapterTests.slowPattern, "妈妈", bookID: book.id, isRegex: true)
        let fine = ShownChapterTests.textRule("老(槐)树", "老$1木", bookID: other.id, isRegex: true)
        fixture.rules.set([slow, fine])
        let library = fixture.library

        let download = Task { try await library.chapter(bookID: book.id, index: 3, urgency: .background) }
        await Self.waitUntil { library.replacementSlots.load.held == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await library.showing[Prepared.key(book, 3)]?.urgency == .background)

        let clock = ContinuousClock()
        let asked = clock.now
        #expect(try await library.shownChapter(bookID: other.id, index: 1).content.text.contains("老槐木"))
        #expect(try await library.shownChapter(bookID: book.id, index: 1).content.text.contains("妈妈"))
        var hits = 0
        for try await _ in library.search(bookID: other.id, query: "老槐木") { hits += 1 }
        #expect(hits > 0)
        #expect(clock.now - asked < .seconds(5))
        print("decision 121: the reader's pages and a search were served \(clock.now - asked) after asked, past a download's runaway text rule")

        // Still waited for, and replacing again.
        #expect(await library.isApplyingReplacements(bookID: book.id, index: 3))
        await Self.waitUntil { library.replacementSlots.load.held == 1 }

        fixture.rules.set([ShownChapterTests.textRule("老槐树", "老柳树", bookID: book.id), fine])
        await library.rulesChanged(bookID: nil)
        let chapter = try await download.value
        #expect(chapter.text.contains("老柳树"))
        #expect(chapter.text.contains(String(repeating: "a", count: 60)))
        #expect(!chapter.text.contains("老槐树"))
        // A flight that gave way gives its slot back only when its matching has stopped.
        await Self.waitUntil { library.replacementSlots.load == (0, 0) }
        #expect(library.replacementSlots.load == (0, 0))
    }

    // MARK: - Books

    /// Two slots, and the reader waits for two chapters of book A that its text rule does
    /// not end on: both slots are A's, as urgent as can be. Playback moves to a chapter of
    /// book B, as urgent: A gives one slot up, B's chapter is made, and both of A's are
    /// still waited for, one of them from its start again. They come when A's rule is put
    /// right.
    @Test func oneBooksRunawayChaptersDoNotHoldEverySlot() async throws {
        let fixture = try LibraryFixture(concurrentReplacements: 2, concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        let other = try await ShownChapterTests.otherBook(fixture)
        let slow = ShownChapterTests.textRule(ShownChapterTests.slowPattern, "妈妈", bookID: book.id, isRegex: true)
        let fine = ShownChapterTests.textRule("老(槐)树", "老$1木", bookID: other.id, isRegex: true)
        fixture.rules.set([slow, fine])
        let library = fixture.library

        let pages = [3, 4].map { index in Task { try await library.shownChapter(bookID: book.id, index: index) } }
        await Self.waitUntil { library.replacementSlots.load.held == 2 }
        try await Task.sleep(for: .milliseconds(100))

        let clock = ContinuousClock()
        let asked = clock.now
        for index in 0..<3 {
            let chapter = try await library.chapter(bookID: other.id, index: index, urgency: .interactive)
            if index == 1 { #expect(chapter.text.contains("老槐木")) }
        }
        #expect(try await library.shownChapter(bookID: other.id, index: 1).content.text.contains("老槐木"))
        #expect(clock.now - asked < .seconds(5))
        for index in [3, 4] {
            #expect(await library.showing[Prepared.key(book, index)]?.waiters.count == 1)
        }
        await Self.waitUntil { library.replacementSlots.load == (2, 0) }

        fixture.rules.set([ShownChapterTests.textRule("老槐树", "老柳树", bookID: book.id), fine])
        await library.rulesChanged(bookID: nil)
        for page in pages {
            let shown = try await page.value
            #expect(shown.content.text.contains("老柳树"))
            #expect(shown.content.text.contains(String(repeating: "a", count: 60)))
        }
        // A flight that gave way gives its slot back only when its matching has stopped.
        await Self.waitUntil { library.replacementSlots.load == (0, 0) }
        #expect(library.replacementSlots.load == (0, 0))
    }

    // MARK: - The counts

    /// Three quarters of the cores at most for both kinds together, and from six cores on
    /// two slots of each kind at least, which is what lets one book's runaway chapters
    /// leave a slot to another book's that are as urgent.
    @Test func theCountsLeaveAQuarterOfTheCoresAndGiveEachKindTwoSlots() {
        #expect(BookLibrary.slotCounts(cores: 1) == (1, nil))
        #expect(BookLibrary.slotCounts(cores: 2) == (1, nil))
        #expect(BookLibrary.slotCounts(cores: 4) == (2, 1))
        #expect(BookLibrary.slotCounts(cores: 6) == (2, 2))
        #expect(BookLibrary.slotCounts(cores: 8) == (4, 2))
        #expect(BookLibrary.slotCounts(cores: 12) == (6, 3))
        for cores in 3...64 {
            let counts = BookLibrary.slotCounts(cores: cores)
            let both = counts.replacements + (counts.preparations ?? 0)
            #expect(counts.replacements >= 1)
            #expect(both < cores)
            // The editor's count beside them still leaves a thread (not with three or
            // four cores, as before; no device NovelHere runs on has so few).
            if cores >= 5 { #expect(both + 1 < cores) }
            if cores >= 6 { #expect(counts.replacements >= 2 && (counts.preparations ?? 0) >= 2) }
        }
    }
}
