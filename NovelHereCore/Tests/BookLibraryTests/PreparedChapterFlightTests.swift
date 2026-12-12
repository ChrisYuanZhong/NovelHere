import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSPlanning
@testable import BookLibrary

/// Decision 121, the pronunciations' side: a chapter is prepared (split, its "Read As" rules
/// applied) off the library's actor, in a task shared by the requests that wait for it. A
/// regex pronunciation has no time limit, so one that does not end must leave the actor
/// free for the rule change that switches it off, and stop when that comes or when nobody
/// waits any more.
@Suite struct PreparedChapterFlightTests {
    static func pronunciation(_ pattern: String, _ replacement: String, bookID: String?, isRegex: Bool = false) -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, isRegex: isRegex, scope: .ttsOnly, bookID: bookID)
    }

    /// Passes `ReplacementRule.validate()`, and does not end on a sentence without an x:
    /// sixty a's are far more than it gets through in the life of a test run.
    static let runawayPattern = "(.+)+x"
    static let slowChapter = ShownChapterTests.slowChapter

    static func slowBook(_ fixture: LibraryFixture) async throws -> BookRecord {
        try await ShownChapterTests.sampleBook(fixture, text: SampleText.simplified + slowChapter)
    }

    static func key(_ book: BookRecord, _ index: Int) -> ChapterKey {
        ChapterKey(bookID: book.id, chapterIndex: index)
    }

    static func ttsText(_ chapter: PreparedChapter) -> String {
        chapter.sentences.map(\.ttsText).joined(separator: "|")
    }

    // MARK: - Off the actor

    /// The chapter is what preparing it in place gives, and it is kept.
    @Test func aChapterPreparedOffTheActorIsTheSameChapter() async throws {
        let fixture = try LibraryFixture()
        let book = try await ShownChapterTests.sampleBook(fixture)
        let rules = [
            Self.pronunciation("母亲", "妈妈", bookID: book.id),
            Self.pronunciation("老(槐)树", "老$1木", bookID: book.id, isRegex: true),
            ShownChapterTests.textRule("石阶", "台阶", bookID: book.id),
        ]
        fixture.rules.set(rules)
        let library = fixture.library

        let chapter = try await library.chapter(bookID: book.id, index: 1)
        let stored = try await library.storedContent(bookID: book.id, index: 1)
        let expected = PreparedChapter(bookID: book.id, index: 1, stored: stored, textHash: chapter.textHash, rules: rules)
        #expect(chapter.sentences == expected.sentences)
        #expect(chapter.text == expected.text)
        #expect(chapter.titleSentences == expected.titleSentences)
        #expect(Self.ttsText(chapter).contains("妈妈"))
        #expect(Self.ttsText(chapter).contains("老槐木"))
        #expect(chapter.text.contains("台阶"))
        #expect(await library.preparedChapters.keys == [Self.key(book, 1)])
        #expect(await library.preparing.isEmpty)
    }

    @Test func requestsForOneChapterShareOnePreparation() async throws {
        let fixture = try LibraryFixture()
        let book = try await ShownChapterTests.sampleBook(fixture)
        fixture.rules.set([Self.pronunciation("母亲", "妈妈", bookID: book.id)])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdPreparing(gate.hold)

        let requests = (0..<4).map { _ in Task { try await library.chapter(bookID: book.id, index: 1) } }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        while await library.preparing[Self.key(book, 1)]?.waiters.count != 4 { await Task.yield() }
        // The actor is free while the chapter is prepared.
        _ = try await library.outline(bookID: book.id)
        gate.open()
        var chapters: [PreparedChapter] = []
        for request in requests { chapters.append(try await request.value) }
        #expect(chapters.allSatisfy { $0.sentences == chapters[0].sentences })
        #expect(Self.ttsText(chapters[0]).contains("妈妈"))
        #expect(gate.replacements == 1)
        #expect(await library.preparing.isEmpty)
    }

    /// A chapter being prepared when its rules change is never served or kept: a
    /// pronunciation changed, then a text rule (which changes the sentences themselves).
    @Test func aRuleChangeDuringAPreparationNeverServesStaleText() async throws {
        let fixture = try LibraryFixture()
        let book = try await ShownChapterTests.sampleBook(fixture)
        let old = Self.pronunciation("母亲", "妈妈", bookID: book.id)
        fixture.rules.set([old])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdPreparing(gate.hold)

        let request = Task { try await library.chapter(bookID: book.id, index: 1) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        var new = old
        new.replacement = "娘"
        fixture.rules.set([new])
        await library.rulesChanged(bookID: nil)
        gate.open()
        let chapter = try await request.value
        #expect(Self.ttsText(chapter).contains("娘"))
        #expect(!Self.ttsText(chapter).contains("妈妈"))
        // The one given up, and the one under the new rules.
        #expect(gate.replacements == 2)
        #expect(Self.ttsText(try await library.chapter(bookID: book.id, index: 1)).contains("娘"))

        let held = ReplacementGate()
        await library.holdPreparing(held.hold)
        let other = Task { try await library.chapter(bookID: book.id, index: 2) }
        var heldStarted = held.started.makeAsyncIterator()
        await heldStarted.next()
        fixture.rules.set([new, ShownChapterTests.textRule("井早已干了", "井早已枯了", bookID: book.id)])
        await library.rulesChanged(bookID: nil)
        held.open()
        let second = try await other.value
        #expect(second.text.contains("井早已枯了"))
        #expect(Self.ttsText(second).contains("娘"))
        #expect(await library.preparing.isEmpty)
    }

    /// What does not concern a book does not start its chapter over: another book's
    /// pronunciation.
    @Test func anotherBooksPronunciationsDoNotStartAChapterOver() async throws {
        let fixture = try LibraryFixture()
        let book = try await ShownChapterTests.sampleBook(fixture)
        let other = try await ShownChapterTests.otherBook(fixture)
        let own = Self.pronunciation("母亲", "妈妈", bookID: book.id)
        fixture.rules.set([own])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdPreparing(gate.hold)

        let request = Task { try await library.chapter(bookID: book.id, index: 1) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        fixture.rules.set([own, Self.pronunciation("老槐树", "老柳树", bookID: other.id)])
        await library.rulesChanged(bookID: nil)
        #expect(await library.preparing[Self.key(book, 1)] != nil)
        gate.open()
        #expect(Self.ttsText(try await request.value).contains("妈妈"))
        #expect(gate.replacements == 1)
    }

    // MARK: - Rules that do not end

    /// The release audit's case: playback asks for a chapter under a "Read As" regex that
    /// does not end. The library's actor stays free (the reader's chapter, the outline, the
    /// editor's count), the rule change that switches the rule off is applied at once, the
    /// matching under the old rules stops (with one slot, the chapter under the new rules
    /// is only prepared once it is free), and whoever waited gets that chapter.
    @Test(.timeLimit(.minutes(1))) func aRuleChangeStopsAPronunciationThatWouldNotEnd() async throws {
        let fixture = try LibraryFixture(concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        var slow = Self.pronunciation(Self.runawayPattern, "y", bookID: book.id, isRegex: true)
        try slow.validate()
        // A regex too, so that the chapter under the new rules needs the one slot.
        let fine = Self.pronunciation("老(槐)树", "老$1木", bookID: book.id, isRegex: true)
        fixture.rules.set([slow, fine])
        let library = fixture.library
        let seen = Locked<[BookTextChange]>([])
        let changes = await library.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                break
            }
        }

        let requests = (0..<2).map { _ in Task { try await library.chapter(bookID: book.id, index: 3) } }
        while await library.preparing[Self.key(book, 3)]?.waiters.count != 2 { await Task.yield() }
        // Time for the expression to be deep in its sixty a's.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await library.preparing[Self.key(book, 3)] != nil)
        // The actor is free meanwhile: for the reader, whose text no pronunciation changes,
        // and for what the Replacements page asks.
        let clock = ContinuousClock()
        let asked = clock.now
        let stored = try await library.storedContent(bookID: book.id, index: 3)
        #expect(try await library.shownChapter(bookID: book.id, index: 3) == ShownChapter(stored: stored))
        _ = try await library.outline(bookID: book.id)
        #expect(await library.matchCount(of: fine, bookID: book.id, chapterIndex: 3) == 1)
        #expect(await !library.isApplyingReplacements(bookID: book.id, index: 3))
        #expect(clock.now - asked < .seconds(5))

        // The rule is switched off.
        slow.isEnabled = false
        fixture.rules.set([slow, fine])
        let changed = clock.now
        await library.rulesChanged(bookID: nil)
        #expect(clock.now - changed < .seconds(5))
        for request in requests {
            let chapter = try await request.value
            #expect(chapter.text == stored.text)
            #expect(Self.ttsText(chapter).contains(String(repeating: "a", count: 60)))
            #expect(Self.ttsText(chapter).contains("老槐木"))
        }
        #expect(clock.now - changed < .seconds(10))
        print("decision 121: a chapter held by a runaway pronunciation was served \(clock.now - changed) after the rule was switched off")
        #expect(await library.preparing.isEmpty)
        await collecting.value
        #expect(seen.value == [.rulesChanged(bookID: book.id)])

        // Switched on again and then removed: given up again, and served without it.
        slow.isEnabled = true
        fixture.rules.set([slow, fine])
        await library.rulesChanged(bookID: nil)
        let again = Task { try await library.chapter(bookID: book.id, index: 3) }
        while await library.preparing[Self.key(book, 3)] == nil { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        fixture.rules.set([fine])
        await library.rulesChanged(bookID: nil)
        #expect(Self.ttsText(try await again.value).contains("老槐木"))
        #expect(await library.preparing.isEmpty)
    }

    /// The other way out: no longer asking. A request whose task is canceled returns at
    /// once; the chapter nobody waits for any more is given up and its matching stopped:
    /// with one slot, another book's chapter under a regex pronunciation is only prepared
    /// once it is free. The rule was not touched.
    @Test(.timeLimit(.minutes(1))) func aPreparationNobodyWaitsForAnyMoreIsGivenUp() async throws {
        let fixture = try LibraryFixture(concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        let other = try await ShownChapterTests.otherBook(fixture)
        fixture.rules.set([
            Self.pronunciation(Self.runawayPattern, "y", bookID: book.id, isRegex: true),
            Self.pronunciation("老(槐)树", "老$1木", bookID: other.id, isRegex: true),
        ])
        let library = fixture.library

        let first = Task { try await library.chapter(bookID: book.id, index: 3) }
        let second = Task { try await library.chapter(bookID: book.id, index: 3) }
        while await library.preparing[Self.key(book, 3)]?.waiters.count != 2 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))

        // One of the two leaves: it has its answer at once, and the other still waits.
        let clock = ContinuousClock()
        let left = clock.now
        first.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await first.value }
        #expect(clock.now - left < .seconds(5))
        #expect(await library.preparing[Self.key(book, 3)]?.waiters.count == 1)

        // The other leaves too: the chapter is given up.
        second.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await second.value }
        #expect(await library.preparing.isEmpty)

        // The only slot is free again: another book's chapter is prepared.
        let chapter = try await library.chapter(bookID: other.id, index: 1)
        #expect(clock.now - left < .seconds(10))
        #expect(Self.ttsText(chapter).contains("老槐木"))
        // A request that is canceled already starts nothing at all,
        let late = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.chapter(bookID: book.id, index: 3)
        }
        await #expect(throws: BookTextError.replacementsUnfinished) { try await late.value }
        #expect(await library.preparing.isEmpty)
        // and one for a chapter that is kept is served as any other.
        let kept = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.chapter(bookID: other.id, index: 1)
        }
        #expect(try await kept.value.sentences == chapter.sentences)
    }

    /// A book without a regex pronunciation takes no slot: its chapters are prepared while
    /// every slot is held by chapters that a runaway rule of another book keeps.
    @Test(.timeLimit(.minutes(1))) func chaptersWithoutARegexPronunciationDoNotWaitForASlot() async throws {
        let fixture = try LibraryFixture(concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        let other = try await ShownChapterTests.otherBook(fixture)
        fixture.rules.set([
            Self.pronunciation(Self.runawayPattern, "y", bookID: book.id, isRegex: true),
            Self.pronunciation("母亲", "妈妈", bookID: other.id),
        ])
        let library = fixture.library

        let held = Task { try await library.chapter(bookID: book.id, index: 3) }
        while await library.preparing[Self.key(book, 3)]?.waiters.count != 1 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        let clock = ContinuousClock()
        let asked = clock.now
        #expect(Self.ttsText(try await library.chapter(bookID: other.id, index: 1)).contains("妈妈"))
        #expect(clock.now - asked < .seconds(5))
        held.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await held.value }
    }

    /// The reader's page never waits behind a pronunciation, which does not apply to it:
    /// chapters held by a runaway "Read As" regex keep slots of their own, not those the
    /// text rules need. With one slot of each kind and the preparation's taken for good,
    /// the reader gets a chapter of the same book that its text rule must still be applied
    /// to, and one of another book, and the editor its count.
    @Test(.timeLimit(.minutes(1))) func aRunawayPronunciationDoesNotHoldTheReadersTextRules() async throws {
        let fixture = try LibraryFixture(concurrentReplacements: 1, concurrentPreparations: 1)
        let book = try await Self.slowBook(fixture)
        let other = try await ShownChapterTests.otherBook(fixture)
        let text = ShownChapterTests.textRule("老(槐)树", "老$1木", bookID: book.id, isRegex: true)
        fixture.rules.set([
            Self.pronunciation(Self.runawayPattern, "y", bookID: book.id, isRegex: true), text,
            ShownChapterTests.textRule("老(槐)树", "老$1木", bookID: other.id, isRegex: true),
        ])
        let library = fixture.library

        // Playback's chapter, and a second one that waits for the slot the first keeps.
        let held = Task { try await library.chapter(bookID: book.id, index: 3) }
        let queued = Task { try await library.chapter(bookID: book.id, index: 2) }
        while await library.preparing[Self.key(book, 3)]?.waiters.count != 1 { await Task.yield() }
        while await library.preparing[Self.key(book, 2)]?.waiters.count != 1 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))

        let clock = ContinuousClock()
        let asked = clock.now
        // Not kept yet: its text rule is applied now, in a slot of the text rules.
        #expect(await !library.shownChapters.keys.contains(Self.key(book, 1)))
        #expect(try await library.shownChapter(bookID: book.id, index: 1).content.text.contains("老槐木"))
        #expect(try await library.shownChapter(bookID: other.id, index: 1).content.text.contains("老槐木"))
        #expect(await library.matchCount(of: text, bookID: book.id, chapterIndex: 1) == 1)
        #expect(await !library.isApplyingReplacements(bookID: book.id, index: 1))
        #expect(clock.now - asked < .seconds(5))
        // The pronunciation still holds its two chapters.
        #expect(await library.preparing[Self.key(book, 3)] != nil)
        #expect(await library.preparing[Self.key(book, 2)] != nil)

        held.cancel()
        queued.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await held.value }
        await #expect(throws: BookTextError.replacementsUnfinished) { try await queued.value }
        #expect(await library.preparing.isEmpty)
    }

    /// With too few cores for two counts the preparations take their turn in the text
    /// rules' slots (`defaultConcurrentPreparations`): the reader's chapter then waits for
    /// one, says so, and is served once the pronunciation is switched off.
    @Test(.timeLimit(.minutes(1))) func withSharedSlotsTheReaderWaitsUntilThePronunciationIsSwitchedOff() async throws {
        let fixture = try LibraryFixture(concurrentReplacements: 1, concurrentPreparations: nil)
        let book = try await Self.slowBook(fixture)
        var slow = Self.pronunciation(Self.runawayPattern, "y", bookID: book.id, isRegex: true)
        let text = ShownChapterTests.textRule("老(槐)树", "老$1木", bookID: book.id, isRegex: true)
        fixture.rules.set([slow, text])
        let library = fixture.library

        let held = Task { try await library.chapter(bookID: book.id, index: 3) }
        while await library.preparing[Self.key(book, 3)]?.waiters.count != 1 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        let page = Task { try await library.shownChapter(bookID: book.id, index: 1) }
        while await library.showing[Self.key(book, 1)]?.waiters.count != 1 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await library.isApplyingReplacements(bookID: book.id, index: 1))

        slow.isEnabled = false
        fixture.rules.set([slow, text])
        let clock = ContinuousClock()
        let changed = clock.now
        await library.rulesChanged(bookID: nil)
        #expect(try await page.value.content.text.contains("老槐木"))
        #expect(try await held.value.text.contains("老槐木"))
        #expect(clock.now - changed < .seconds(10))
        #expect(await library.preparing.isEmpty)
    }
}
