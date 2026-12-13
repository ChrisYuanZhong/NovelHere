import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSPlanning
@testable import BookLibrary

/// Decision 121: the library serves each chapter as shown (the stored chapter with the
/// book's text rules applied) together with its map to the stored text, makes it off the
/// actor, keeps only what the rules in effect made, applies every rule in full however long
/// it takes, and gives up a chapter whose rules changed while it was being made.
@Suite struct ShownChapterTests {
    static func sampleBook(_ fixture: LibraryFixture, text: String = SampleText.simplified) async throws -> BookRecord {
        try await fixture.importNew(try fixture.write(try SampleText.data(text, .utf8), named: "b.txt"))
    }

    static func textRule(_ pattern: String, _ replacement: String, bookID: String?, isRegex: Bool = false) -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, isRegex: isRegex, scope: .displayAndTTS, bookID: bookID)
    }

    static func key(_ book: BookRecord, _ index: Int) -> ChapterKey {
        ChapterKey(bookID: book.id, chapterIndex: index)
    }

    // MARK: - Serving

    @Test func displayChapterAndChapterShareOneText() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id), ReplacementRule(pattern: "妈妈", replacement: "娘")])
        let library = fixture.library
        let stored = try await library.storedContent(bookID: book.id, index: 1)
        let shown = try await library.shownChapter(bookID: book.id, index: 1)
        let display = try await library.displayChapter(bookID: book.id, index: 1)
        let prepared = try await library.chapter(bookID: book.id, index: 1)

        #expect(display == shown.content)
        #expect(prepared.text == shown.content.text)
        #expect(prepared.offsets == shown.offsets)
        #expect(shown.content.text == stored.text.replacingOccurrences(of: "母亲", with: "妈妈"))
        #expect(shown.content.title == stored.title)
        // The pronunciation is spoken over the replaced text, and shown nowhere.
        #expect(prepared.sentences.contains { $0.ttsText.contains("娘") })
        #expect(!prepared.sentences.contains { $0.ttsText.contains("妈妈") || $0.ttsText.contains("母亲") })
        // Every sentence is the shown text at its range and the stored text at its stored one.
        let shownUnits = Array(shown.content.text.utf16)
        let match = try #require(stored.text.utf16Range(of: "母亲"))
        for sentence in prepared.sentences {
            #expect(sentence.sentence.range.upperBound <= shownUnits.count)
            #expect(sentence.storedRange == shown.offsets.stored(fromShown: sentence.sentence.range))
        }
        #expect(shown.offsets.shown(fromStored: match) == match)
        #expect(prepared.textHash == StableHash.sha256Hex(stored.text))
        #expect(fixture.rules.loads == 1)
    }

    @Test func aBookWithoutTextRulesIsServedAsStored() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        // A text rule of another book, a disabled one, and a pronunciation of this book.
        var disabled = Self.textRule("母亲", "妈妈", bookID: book.id)
        disabled.isEnabled = false
        fixture.rules.set([
            Self.textRule("母亲", "妈妈", bookID: "another"), disabled,
            ReplacementRule(pattern: "母亲", replacement: "妈妈", bookID: book.id),
        ])
        let gate = ReplacementGate()
        await fixture.library.holdReplacements(gate.hold)
        for index in 0..<book.chapterCount {
            let stored = try await fixture.library.storedContent(bookID: book.id, index: index)
            let shown = try await fixture.library.shownChapter(bookID: book.id, index: index)
            #expect(shown == ShownChapter(stored: stored))
            #expect(shown.offsets.isIdentity)
            #expect(try await fixture.library.chapter(bookID: book.id, index: index).offsets.isIdentity)
        }
        // Nothing was replaced, off the actor or on it, and nothing is kept.
        #expect(gate.replacements == 0)
        #expect(await fixture.library.shownChapters.count == 0)
    }

    @Test func onlyChaptersARuleChangedAreKept() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id)])
        let library = fixture.library
        // The title page has no 母亲: it is the stored content, and is not kept.
        let titlePage = try await library.shownChapter(bookID: book.id, index: 0)
        #expect(titlePage == ShownChapter(stored: try await library.storedContent(bookID: book.id, index: 0)))
        let first = try await library.shownChapter(bookID: book.id, index: 1)
        #expect(await library.shownChapters.keys == [Self.key(book, 1)])
        #expect(await library.shownChapters.totalCost == ShownChapterCost.bytes(of: first))

        // A kept chapter is served without reading the rows again.
        fixture.catalog.setFailing([.read])
        #expect(try await library.shownChapter(bookID: book.id, index: 1) == first)
    }

    @Test func theCostOfAShownChapterCountsItsTextRunsAndEdits() {
        let text = "第一章 风起\n天色渐渐暗了下来。他推开门，走进院子。\n雨还在下。"
        let content = ChapterContent(
            title: "第一章 风起", text: text, styleRuns: [.init(range: 0..<6, kind: .heading(level: 1))])
        let plain = ShownChapter(stored: content)
        let replaced = TextReplacer(rules: [Self.textRule("院子", "院", bookID: nil)], bookID: nil).apply(to: content)
        let header = PreparedChapterCost.heapStringHeader
        #expect(
            ShownChapterCost.bytes(of: plain)
                == text.utf8.count + header + content.title.utf8.count + header + MemoryLayout<ChapterContent.StyleRun>.stride)
        #expect(replaced.offsets.edits.count == 1)
        #expect(
            ShownChapterCost.bytes(of: replaced)
                == ShownChapterCost.bytes(of: plain) - "子".utf8.count + MemoryLayout<OffsetMap.Edit>.stride)
    }

    @Test func shownChaptersAreDroppedWithTheRules() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let other = try await Self.sampleBook(fixture, text: SampleText.simplifiedUpdated)
        let rule = Self.textRule("母亲", "妈妈", bookID: book.id)
        let otherRule = Self.textRule("母亲", "阿妈", bookID: other.id)
        fixture.rules.set([rule, otherRule])
        let library = fixture.library
        _ = try await library.shownChapter(bookID: book.id, index: 1)
        _ = try await library.shownChapter(bookID: book.id, index: 2)
        _ = try await library.shownChapter(bookID: other.id, index: 3)
        #expect(await library.shownChapters.count == 3)

        // A pronunciation of the book: its shown text stays, and stays kept.
        let spoken = ReplacementRule(pattern: "妈妈", replacement: "娘", bookID: book.id)
        fixture.rules.set([rule, otherRule, spoken])
        await library.rulesChanged(bookID: nil)
        #expect(await library.shownChapters.count == 3)

        // The book's text rule changed: its chapters go, the other book's stay.
        fixture.rules.set([Self.textRule("母亲", "娘亲", bookID: book.id), otherRule, spoken])
        await library.rulesChanged(bookID: nil)
        #expect(await library.shownChapters.keys == [Self.key(other, 3)])
        #expect(try await library.shownChapter(bookID: book.id, index: 1).content.text.contains("娘亲"))
        #expect(try await library.shownChapter(bookID: other.id, index: 3).content.text.contains("阿妈"))

        // A book replaced or deleted takes its shown chapters along.
        _ = try await library.reimport(bookID: other.id)
        #expect(await library.shownChapters.keys == [Self.key(book, 1)])
        try await library.deleteBook(id: book.id)
        #expect(await library.shownChapters.count == 0)
        #expect(await library.replacers[book.id] == nil)
    }

    // MARK: - Off the actor

    /// A rule change while a chapter is being replaced: the text made under the old rules
    /// is neither served nor kept, by `shownChapter` or by `chapter`.
    @Test func aRuleChangeDuringAReplacementNeverKeepsStaleText() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id)])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)

        let shownRequest = Task { try await library.shownChapter(bookID: book.id, index: 1) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        // The replacement under 妈妈 is in flight; another request waits for the same one.
        let preparedRequest = Task { try await library.chapter(bookID: book.id, index: 1) }
        fixture.rules.set([Self.textRule("母亲", "娘亲", bookID: book.id)])
        await library.rulesChanged(bookID: nil)
        // Answered meanwhile: the actor is not held by the replacement.
        _ = try await library.outline(bookID: book.id)
        gate.open()

        let shown = try await shownRequest.value
        let prepared = try await preparedRequest.value
        for text in [shown.content.text, prepared.text] {
            #expect(text.contains("娘亲"))
            #expect(!text.contains("妈妈"))
        }
        #expect(prepared.offsets == shown.offsets)
        #expect(await library.shownChapters.keys == [Self.key(book, 1)])
        // The kept chapter is the new one: served without reading the rows again.
        fixture.catalog.setFailing([.read])
        #expect(try await library.shownChapter(bookID: book.id, index: 1) == shown)
        fixture.catalog.setFailing([])
        #expect(try await library.chapter(bookID: book.id, index: 1).text == shown.content.text)
        // One replacement under the old rules, thrown away, and one under the new.
        #expect(gate.replacements == 2)
        #expect(await library.showing.isEmpty)
    }

    /// The same while the stored text changes under the replacement (a re-import).
    @Test func aBookReplacedDuringAReplacementIsShownAnew() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id)])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)

        let request = Task { try await library.shownChapter(bookID: book.id, index: 2) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        let updated = SampleText.simplified.replacingOccurrences(of: "井早已干了", with: "井早已枯了")
        _ = try await library.reimport(bookID: book.id, from: try fixture.write(try SampleText.data(updated, .utf8), named: "c.txt"))
        gate.open()

        let shown = try await request.value
        #expect(shown.content.text.contains("井早已枯了"))
        #expect(shown.content.text.contains("妈妈"))
        #expect(shown.offsets.storedLength == (try await library.storedContent(bookID: book.id, index: 2)).text.utf16.count)
    }

    @Test func requestsForOneChapterShareOneReplacement() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id)])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)

        let requests = (0..<4).map { _ in Task { try await library.shownChapter(bookID: book.id, index: 1) } }
        let prepared = Task { try await library.chapter(bookID: book.id, index: 1) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        gate.open()
        var chapters: [ShownChapter] = []
        for request in requests { chapters.append(try await request.value) }
        #expect(chapters.allSatisfy { $0 == chapters[0] })
        #expect(try await prepared.value.text == chapters[0].content.text)
        #expect(gate.replacements == 1)
    }

    // MARK: - Rules that are slow

    /// 母亲, or a run of a's up to the end of its line, matched in a way that takes forever
    /// on a line of a's that ends otherwise.
    static let slowPattern = "母亲|(a+)+$"
    static let slowChapter = "\n\n第三章 长夜\n" + String(repeating: "a", count: 60) + "!\n母亲和老槐树都睡了。"

    /// No rule is left out for being slow (decision 121): the request waits, nothing is
    /// announced, and the chapter comes with every rule applied. The slow rule is stood for
    /// by a replacement the test holds, so that no processor time is burned for it.
    @Test func aChapterThatTakesLongIsWaitedForWithEveryRuleApplied() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let slow = Self.textRule("母亲|(x+)+$", "妈妈", bookID: book.id, isRegex: true)
        let rules = [slow, Self.textRule("老槐树", "老柳树", bookID: book.id)]
        fixture.rules.set(rules)
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)
        let seen = Locked<[BookTextChange]>([])
        let changes = await library.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                if case .rulesChanged = change { break }
            }
        }

        #expect(await !library.isApplyingReplacements(bookID: book.id, index: 1))
        let request = Task { try await library.chapter(bookID: book.id, index: 1) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        // Far longer than any limit there used to be, as the library's clocks see it: it
        // has none. Meanwhile the reader can ask what the chapter waits for, and everything
        // that needs no replacing is answered.
        try await Task.sleep(for: .milliseconds(300))
        #expect(await library.isApplyingReplacements(bookID: book.id, index: 1))
        #expect(await !library.isApplyingReplacements(bookID: book.id, index: 2))
        _ = try await library.storedContent(bookID: book.id, index: 1)
        _ = await library.matchCount(of: slow, bookID: book.id, chapterIndex: 2)
        gate.open()

        let chapter = try await request.value
        #expect(chapter.text.contains("妈妈"))
        #expect(!chapter.text.contains("母亲"))
        #expect(chapter.text.contains("老柳树"))
        #expect(await !library.isApplyingReplacements(bookID: book.id, index: 1))
        // Nothing was told about the wait: a marker after everything it could have sent.
        fixture.rules.set(rules + [ReplacementRule(pattern: "船", replacement: "舟", bookID: book.id)])
        await library.rulesChanged(bookID: nil)
        await collecting.value
        #expect(seen.value == [.rulesChanged(bookID: book.id)])
    }

    /// Decision 121: a rule that does not end is ended by changing the rules. The chapter
    /// being made under it is given up and its matching stopped (with one chapter replaced
    /// at a time, the next is only made once the thread is free), and whoever waited gets
    /// the chapter of the new rules. Changing the rules does not wait for the chapter.
    @Test(.timeLimit(.minutes(1))) func aRuleChangeStopsMatchingThatWouldNotEnd() async throws {
        let fixture = try LibraryFixture(concurrentReplacements: 1)
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        var slow = Self.textRule(Self.slowPattern, "妈妈", bookID: book.id, isRegex: true)
        let fine = Self.textRule("老槐树", "老柳树", bookID: book.id)
        fixture.rules.set([slow, fine])
        let library = fixture.library
        // Nothing is held: the gate only tells when the replacement starts, and counts.
        let gate = ReplacementGate()
        gate.open()
        await library.holdReplacements(gate.hold)

        let shownRequest = Task { try await library.shownChapter(bookID: book.id, index: 3) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        let preparedRequest = Task { try await library.chapter(bookID: book.id, index: 3) }
        // Time for the expression to be deep in its sixty a's.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await library.isApplyingReplacements(bookID: book.id, index: 3))
        // The actor is free meanwhile, also for what the Replacements page asks.
        _ = try await library.outline(bookID: book.id)
        #expect(await library.matchCount(of: fine, bookID: book.id, chapterIndex: 1) == 1)

        // The rule is switched off.
        slow.isEnabled = false
        fixture.rules.set([slow, fine])
        let clock = ContinuousClock()
        let changed = clock.now
        await library.rulesChanged(bookID: nil)
        let shown = try await shownRequest.value
        let prepared = try await preparedRequest.value
        #expect(clock.now - changed < .seconds(10))
        print("decision 121: a chapter held by a runaway rule was served \(clock.now - changed) after the rule was switched off")
        for text in [shown.content.text, prepared.text] {
            #expect(text.contains("母亲和老柳树"))
            #expect(text.contains(String(repeating: "a", count: 60) + "!"))
        }
        #expect(await library.showing.isEmpty)
        #expect(await !library.isApplyingReplacements(bookID: book.id, index: 3))
        // One replacement given up, the count, and one replacement under the new rules.
        #expect(gate.replacements == 3)

        // Switched on again and then removed: given up again, and served as stored.
        slow.isEnabled = true
        fixture.rules.set([slow])
        await library.rulesChanged(bookID: nil)
        let again = Task { try await library.shownChapter(bookID: book.id, index: 3) }
        while await !library.isApplyingReplacements(bookID: book.id, index: 3) { await Task.yield() }
        fixture.rules.set([])
        await library.rulesChanged(bookID: nil)
        let stored = try await library.storedContent(bookID: book.id, index: 3)
        #expect(try await again.value == ShownChapter(stored: stored))
        #expect(await library.showing.isEmpty)
    }

    // MARK: - Chapters nobody waits for

    /// A second book, with other text than `sampleBook`'s.
    static func otherBook(_ fixture: LibraryFixture) async throws -> BookRecord {
        let text = SampleText.simplified.replacingOccurrences(of: "井早已干了", with: "井早已枯了")
        return try await fixture.importNew(try fixture.write(try SampleText.data(text, .utf8), named: "other.txt"))
    }

    /// Decision 121: the other way out of a rule that does not end is to stop asking. The
    /// request whose task is canceled returns at once, and the chapter nobody waits for
    /// is given up, its matching stopped: with one chapter replaced at a time, another
    /// book's chapter is only made once the thread is free. The rule was not touched.
    @Test(.timeLimit(.minutes(1))) func aChapterNobodyWaitsForAnyMoreIsGivenUp() async throws {
        let fixture = try LibraryFixture(concurrentReplacements: 1)
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        let other = try await Self.otherBook(fixture)
        fixture.rules.set([
            Self.textRule(Self.slowPattern, "妈妈", bookID: book.id, isRegex: true),
            Self.textRule("老槐树", "老柳树", bookID: other.id),
        ])
        let library = fixture.library
        // Nothing is held: the gate only tells when the replacement starts.
        let gate = ReplacementGate()
        gate.open()
        await library.holdReplacements(gate.hold)

        // The reader's chapter, and the same one asked for by playback.
        let shownRequest = Task { try await library.shownChapter(bookID: book.id, index: 3) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        let preparedRequest = Task { try await library.chapter(bookID: book.id, index: 3) }
        while await library.showing[Self.key(book, 3)]?.waiters.count != 2 { await Task.yield() }
        // Time for the expression to be deep in its sixty a's.
        try await Task.sleep(for: .milliseconds(100))

        // One of the two leaves: it has its answer at once, and the other still waits.
        let clock = ContinuousClock()
        let left = clock.now
        shownRequest.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await shownRequest.value }
        #expect(clock.now - left < .seconds(5))
        #expect(await library.isApplyingReplacements(bookID: book.id, index: 3))

        // The other leaves too (the reader closed the book): the chapter is given up.
        preparedRequest.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await preparedRequest.value }
        #expect(await library.showing.isEmpty)
        #expect(await !library.isApplyingReplacements(bookID: book.id, index: 3))

        // The only slot is free again: another book's chapter is made.
        let shown = try await library.shownChapter(bookID: other.id, index: 1)
        #expect(clock.now - left < .seconds(10))
        #expect(shown.content.text.contains("老柳树"))
        // A request that is canceled already starts no matching at all.
        let late = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.shownChapter(bookID: book.id, index: 3)
        }
        await #expect(throws: BookTextError.replacementsUnfinished) { try await late.value }
        #expect(await library.showing.isEmpty)
    }

    /// A request that leaves does not take the chapter from the others: they get it, made
    /// once.
    @Test func aRequestThatLeavesDoesNotEndTheChapterForTheOthers() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id)])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)

        let leaving = Task { try await library.shownChapter(bookID: book.id, index: 1) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        let staying = Task { try await library.chapter(bookID: book.id, index: 1) }
        while await library.showing[Self.key(book, 1)]?.waiters.count != 2 { await Task.yield() }
        leaving.cancel()
        await #expect(throws: BookTextError.replacementsUnfinished) { try await leaving.value }
        #expect(await library.isApplyingReplacements(bookID: book.id, index: 1))
        gate.open()

        #expect(try await staying.value.text.contains("妈妈"))
        #expect(gate.replacements == 1)
        #expect(await library.showing.isEmpty)
        // A canceled request for a chapter that needs no waiting is served as any other.
        let kept = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.shownChapter(bookID: book.id, index: 1)
        }
        #expect(try await kept.value.content.text.contains("妈妈"))
    }

    /// A rule may take long, so what does not concern a book must not start its chapter
    /// over: an import of another book, another book's rules, another book's caches
    /// dropped. A change of its own rules still does (`aRuleChangeDuringAReplacementNever
    /// KeepsStaleText`).
    @Test func anotherBooksChangesDoNotStartAChapterOver() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let other = try await Self.otherBook(fixture)
        let own = Self.textRule("母亲", "妈妈", bookID: book.id)
        fixture.rules.set([own])
        let library = fixture.library
        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)

        let request = Task { try await library.chapter(bookID: book.id, index: 1) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        // The other book gets a text rule, is re-imported, and its caches are dropped.
        fixture.rules.set([own, Self.textRule("老槐树", "老柳树", bookID: other.id)])
        await library.rulesChanged(bookID: nil)
        let updated = SampleText.simplified.replacingOccurrences(of: "井早已干了", with: "井早已没了")
        _ = try await library.reimport(bookID: other.id, from: try fixture.write(try SampleText.data(updated, .utf8), named: "d.txt"))
        await library.dropCaches(ofBook: other.id)
        #expect(await library.isApplyingReplacements(bookID: book.id, index: 1))
        gate.open()

        #expect(try await request.value.text.contains("妈妈"))
        // Made once: nothing gave it up.
        #expect(gate.replacements == 1)
        #expect(try await library.shownChapter(bookID: other.id, index: 1).content.text.contains("老柳树"))
    }

    /// At most as many chapters are replaced at once as there are slots; the others wait
    /// in order, without a thread.
    @Test func replacementsWaitForAFreeSlot() async {
        let slots = ReplacementSlots(1)
        let first = slots.claim(bookID: "a", urgency: .interactive)
        #expect(await slots.take(first))
        let order = Locked<[Int]>([])
        let second = Task {
            // As urgent, and there is one slot: it waits (`ReplacementSlotsTests`).
            let claim = slots.claim(bookID: "b", urgency: .interactive)
            #expect(await slots.take(claim))
            order.set(order.value + [2])
            slots.give(claim)
        }
        for _ in 0..<50 { await Task.yield() }
        #expect(order.value.isEmpty)
        order.set([1])
        #expect(!slots.give(first))
        await second.value
        #expect(order.value == [1, 2])
        // Free again, for one at a time.
        #expect(await slots.take(first))
        slots.give(first)
        #expect(slots.load == (0, 0))
    }

    /// A book directory may still hold the file an earlier build wrote for rules it left
    /// out as too slow. Nothing reads it: the rule it names is applied.
    @Test func aLeftoverFileOfRulesLeftOutIsIgnored() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let rule = Self.textRule("母亲", "妈妈", bookID: book.id)
        fixture.rules.set([rule])
        let leftover = """
            {"stalled":["\(rule.id.uuidString)"],\
            "textRules":[{"id":"\(rule.id.uuidString)","pattern":"母亲","replacement":"妈妈","isRegex":false}]}
            """
        try Data(leftover.utf8).write(to: fixture.directory(of: book.id).appendingPathComponent("stalled-rules.json"))
        let library = fixture.relaunched()
        #expect(try await library.chapter(bookID: book.id, index: 1).text.contains("妈妈"))
    }

    // MARK: - Rules lost and found

    /// Decision 121: rules that could not be loaded after a change, then can: what the
    /// change did cannot be told any more and the readers hold (or failed to fetch) text of
    /// the rules before, so the load is a change of every book's text, not of its speech.
    @Test func rulesLoadedAgainAfterAFailedChangeAreAChangeOfText() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let library = fixture.library
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id)])
        _ = try await library.chapter(bookID: book.id, index: 1)

        let seen = Locked<[BookTextChange]>([])
        let changes = await library.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                if case .rulesChanged(bookID: "marker") = change { break }
            }
        }
        fixture.rules.setFailing(true)
        await library.rulesChanged(bookID: nil)
        // Still none: everyone was told already, and is told nothing new.
        await library.rulesChanged(bookID: book.id)
        await #expect(throws: BookTextError.storage) { try await library.chapter(bookID: book.id, index: 1) }

        fixture.rules.setFailing(false)
        fixture.rules.set([Self.textRule("母亲", "娘亲", bookID: book.id)])
        await library.rulesChanged(bookID: book.id)
        #expect(try await library.chapter(bookID: book.id, index: 1).text.contains("娘亲"))
        // From here on changes are compared again: one that changes nothing says nothing.
        await library.rulesChanged(bookID: nil)

        // The marker: a first load of another library's kind cannot be made here, so the
        // stream is ended by a pronunciation rule of a book named for it.
        fixture.rules.set([
            Self.textRule("母亲", "娘亲", bookID: book.id), ReplacementRule(pattern: "船", replacement: "舟", bookID: "marker"),
        ])
        await library.rulesChanged(bookID: nil)
        await collecting.value
        #expect(seen.value == [
            .textChanged(bookID: nil), .rulesChanged(bookID: book.id), .textChanged(bookID: nil),
            .rulesChanged(bookID: "marker"),
        ])
    }

    /// The same when a chapter request is what loads them: the request is served under the
    /// new rules, and everyone else is told.
    @Test func rulesLoadedAgainByAChapterRequestAreAnnounced() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let library = fixture.library
        fixture.rules.set([Self.textRule("母亲", "妈妈", bookID: book.id)])
        _ = try await library.chapter(bookID: book.id, index: 1)
        fixture.rules.setFailing(true)
        await library.rulesChanged(bookID: nil)

        fixture.rules.set([Self.textRule("母亲", "娘亲", bookID: book.id)])
        fixture.rules.setFailing(false)
        let seen = Locked<[BookTextChange]>([])
        let changes = await library.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                if case .rulesChanged = change { break }
            }
        }
        #expect(try await library.chapter(bookID: book.id, index: 1).text.contains("娘亲"))
        // The chapter that brought the rules back is one of them, and is kept.
        #expect(await library.preparedChapters.count == 1)
        _ = try await library.chapter(bookID: book.id, index: 2)
        // Told once; changes are compared again from here on.
        fixture.rules.set([
            Self.textRule("母亲", "娘亲", bookID: book.id), ReplacementRule(pattern: "船", replacement: "舟", bookID: book.id),
        ])
        await library.rulesChanged(bookID: nil)
        await collecting.value
        #expect(seen.value == [.textChanged(bookID: nil), .rulesChanged(bookID: book.id)])
    }

    // MARK: - The editor's count

    @Test func aRuleIsCountedInTheTextItWouldSee() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        let first = Self.textRule("母亲", "妈妈", bookID: book.id)
        let second = Self.textRule("妈妈", "娘", bookID: book.id)
        fixture.rules.set([first, second])
        let library = fixture.library

        // Each saved rule sees the text the rules before it left.
        #expect(await library.matchCount(of: first, bookID: book.id, chapterIndex: 1) == 1)
        #expect(await library.matchCount(of: second, bookID: book.id, chapterIndex: 1) == 1)
        // Edited, not saved yet: counted as edited, where the saved one stands.
        var edited = first
        edited.pattern = "[，。]"
        edited.isRegex = true
        #expect(await library.matchCount(of: edited, bookID: book.id, chapterIndex: 1) == 10)
        // A new rule and a pronunciation see the text under every text rule.
        #expect(await library.matchCount(of: Self.textRule("娘", "", bookID: book.id), bookID: book.id, chapterIndex: 1) == 1)
        #expect(await library.matchCount(of: Self.textRule("母亲", "", bookID: book.id), bookID: book.id, chapterIndex: 1) == 0)
        let spoken = ReplacementRule(pattern: "娘", replacement: "妈", bookID: book.id)
        #expect(await library.matchCount(of: spoken, bookID: book.id, chapterIndex: 1) == 1)

        let nested = Self.textRule("娘|(a+)+$", "", bookID: book.id, isRegex: true)
        #expect(await library.matchCount(of: nested, bookID: book.id, chapterIndex: 1) == 1)
        // Nothing to count in: no such chapter, no such book.
        #expect(await library.matchCount(of: first, bookID: book.id, chapterIndex: 9) == 0)
        #expect(await library.matchCount(of: first, bookID: "another", chapterIndex: 1) == 0)
        // Counting keeps nothing and changes nothing.
        #expect(await library.shownChapters.count == 0)
    }

    /// Decision 121: the editor cancels its question whenever the user types on, and the
    /// count stops with it. A count has no time limit, so without that an expression that
    /// does not end would go on matching, off the actor, once for every pause in the typing.
    @Test(.timeLimit(.minutes(1))) func aCountIsGivenUpWithItsTask() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        let library = fixture.library
        let slow = Self.textRule("娘|(a+)+$", "", bookID: book.id, isRegex: true)
        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)

        let clock = ContinuousClock()
        let start = clock.now
        let counting = Task { await library.matchCount(of: slow, bookID: book.id, chapterIndex: 3) }
        var started = gate.started.makeAsyncIterator()
        await started.next()
        gate.open()
        // The count is under way off the actor, in an expression that does not end; its
        // asker goes away.
        try await Task.sleep(for: .milliseconds(100))
        counting.cancel()
        #expect(await counting.value == 0)
        #expect(clock.now - start < .seconds(10))
        // A count that is canceled before it is asked does no work at all.
        let late = Task { () -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            return await library.matchCount(of: slow, bookID: book.id, chapterIndex: 3)
        }
        #expect(await late.value == 0)
        #expect(gate.replacements == 1)
    }
}
