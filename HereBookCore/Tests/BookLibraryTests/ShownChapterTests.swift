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
/// actor, keeps only what the rules in effect made, and leaves a rule that is too slow out
/// of the whole book.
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
        let replaced = TextReplacer(rules: [Self.textRule("院子", "院", bookID: nil)], bookID: nil).apply(to: content).chapter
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

    // MARK: - Rules that are too slow

    /// 母亲, or a run of a's up to the end of its line, matched in a way that takes forever
    /// on a line of a's that ends otherwise.
    static let slowPattern = "母亲|(a+)+$"
    /// Long enough that a rule which is fast is never cut short on a busy machine, short
    /// enough for a test to wait out a rule that never ends.
    static let shortBudget: Duration = .milliseconds(250)
    static let slowChapter = "\n\n第三章 长夜\n" + String(repeating: "a", count: 60) + "!\n母亲和老槐树都睡了。"

    @Test func aRuleTooSlowForOneChapterIsLeftOutOfTheWholeBook() async throws {
        let fixture = try LibraryFixture(replacementBudget: Self.shortBudget)
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        let slow = Self.textRule(Self.slowPattern, "妈妈", bookID: book.id, isRegex: true)
        let fine = Self.textRule("老槐树", "老柳树", bookID: book.id)
        fixture.rules.set([slow, fine])
        let library = fixture.library

        // Fast where there are no a's: the rule applies, and nothing is left out.
        let first = try await library.chapter(bookID: book.id, index: 1)
        #expect(first.text.contains("妈妈"))
        #expect(first.text.contains("老柳树"))
        #expect(await library.stalledRules(bookID: book.id).isEmpty)

        let changes = await library.changes()
        let third = try await library.shownChapter(bookID: book.id, index: 3)
        // The chapter it stalled in is made without it, and with the other rule.
        #expect(third.content.text.contains("母亲和老柳树"))
        #expect(await library.stalledRules(bookID: book.id) == [slow.id])
        #expect(await firstChange(of: changes) == .textChanged(bookID: book.id))
        #expect(await library.shownChapters.keys == [Self.key(book, 3)])
        #expect(await library.preparedChapters.count == 0)

        // So is every other chapter from now on, also the one it was fast in.
        let again = try await library.chapter(bookID: book.id, index: 1)
        #expect(again.text.contains("母亲"))
        #expect(!again.text.contains("妈妈"))
        #expect(again.text.contains("老柳树"))
        #expect(try await library.shownChapter(bookID: book.id, index: 3) == third)
        #expect(await library.stalledRules(bookID: "another").isEmpty)

        // A pronunciation rule changing does not bring it back; its own text rules changing does.
        fixture.rules.set([slow, fine, ReplacementRule(pattern: "老柳树", replacement: "柳树", bookID: book.id)])
        await library.rulesChanged(bookID: nil)
        #expect(await library.stalledRules(bookID: book.id) == [slow.id])
        #expect(try await library.chapter(bookID: book.id, index: 1).text.contains("母亲"))

        var mended = slow
        mended.pattern = "母亲"
        fixture.rules.set([mended, fine])
        await library.rulesChanged(bookID: nil)
        #expect(await library.stalledRules(bookID: book.id).isEmpty)
        #expect(try await library.shownChapter(bookID: book.id, index: 3).content.text.contains("妈妈和老柳树"))
        #expect(await library.stalledRules(bookID: book.id).isEmpty)
    }

    /// The stall is told once, to the requests that wait for the chapter together too.
    @Test func aStallIsToldOnce() async throws {
        let fixture = try LibraryFixture(replacementBudget: Self.shortBudget)
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        let slow = Self.textRule(Self.slowPattern, "妈妈", bookID: book.id, isRegex: true)
        fixture.rules.set([slow])
        let library = fixture.library
        let seen = Locked<[BookTextChange]>([])
        let changes = await library.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                if case .rulesChanged = change { break }
            }
        }
        let requests = (0..<3).map { _ in Task { try await library.chapter(bookID: book.id, index: 3) } }
        for request in requests {
            #expect(try await request.value.text.contains("母亲和老槐树"))
        }
        _ = try await library.chapter(bookID: book.id, index: 1)
        _ = try await library.chapter(bookID: book.id, index: 3)
        // A marker after everything the stall could send.
        fixture.rules.set([slow, ReplacementRule(pattern: "船", replacement: "舟", bookID: book.id)])
        await library.rulesChanged(bookID: nil)
        await collecting.value
        #expect(seen.value == [.textChanged(bookID: book.id), .rulesChanged(bookID: book.id)])
    }

    static func stalledRulesFile(_ fixture: LibraryFixture, _ book: BookRecord) -> URL {
        fixture.directory(of: book.id).appendingPathComponent("stalled-rules.json")
    }

    static func hasStalledRulesFile(_ fixture: LibraryFixture, _ book: BookRecord) -> Bool {
        FileManager.default.fileExists(atPath: stalledRulesFile(fixture, book).path)
    }

    /// Decision 121: a rule left out stays out at the next launch, from the first chapter
    /// served and without the slow chapter being touched again; else the chapters read
    /// first would have the rule and the book's text would flip at every launch.
    @Test func aRuleLeftOutStaysOutAcrossLaunches() async throws {
        let fixture = try LibraryFixture(replacementBudget: Self.shortBudget)
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        let slow = Self.textRule(Self.slowPattern, "妈妈", bookID: book.id, isRegex: true)
        let fine = Self.textRule("老槐树", "老柳树", bookID: book.id)
        fixture.rules.set([slow, fine])
        #expect(try await fixture.library.chapter(bookID: book.id, index: 1).text.contains("妈妈"))
        // Nothing is written for a book no rule was left out of.
        #expect(!Self.hasStalledRulesFile(fixture, book))
        _ = try await fixture.library.shownChapter(bookID: book.id, index: 3)
        #expect(await fixture.library.stalledRules(bookID: book.id) == [slow.id])
        #expect(Self.hasStalledRulesFile(fixture, book))

        // The next launch: the rule is out before any chapter is made, and nothing is told.
        let next = fixture.relaunched(replacementBudget: Self.shortBudget)
        let seen = Locked<[BookTextChange]>([])
        let changes = await next.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                if case .rulesChanged = change { break }
            }
        }
        let first = try await next.chapter(bookID: book.id, index: 1)
        #expect(first.text.contains("母亲"))
        #expect(!first.text.contains("妈妈"))
        #expect(first.text.contains("老柳树"))
        #expect(await next.stalledRules(bookID: book.id) == [slow.id])
        #expect(try await next.shownChapter(bookID: book.id, index: 3).content.text.contains("母亲和老柳树"))
        // A pronunciation changing does not bring it back, in this launch or the one after.
        let spoken = ReplacementRule(pattern: "老柳树", replacement: "柳树", bookID: book.id)
        fixture.rules.set([slow, fine, spoken])
        await next.rulesChanged(bookID: nil)
        await collecting.value
        #expect(seen.value == [.rulesChanged(bookID: book.id)])
        #expect(await next.stalledRules(bookID: book.id) == [slow.id])
        let third = fixture.relaunched(replacementBudget: Self.shortBudget)
        #expect(await third.stalledRules(bookID: book.id) == [slow.id])
        #expect(try await third.chapter(bookID: book.id, index: 1).text.contains("母亲"))

        // The book's text rules changing does, as before, and the file goes.
        var mended = slow
        mended.pattern = "母亲"
        fixture.rules.set([mended, fine, spoken])
        await third.rulesChanged(bookID: nil)
        #expect(await third.stalledRules(bookID: book.id).isEmpty)
        #expect(!Self.hasStalledRulesFile(fixture, book))
        #expect(try await third.shownChapter(bookID: book.id, index: 3).content.text.contains("妈妈和老柳树"))
        #expect(!Self.hasStalledRulesFile(fixture, book))
    }

    /// A stall holds for the rules and the text it was found with: text rules changed while
    /// the library did not know of the stall (another launch), a re-import and a delete
    /// each end it.
    @Test func aStallFromOtherRulesOrAnotherTextDoesNotCount() async throws {
        let fixture = try LibraryFixture(replacementBudget: Self.shortBudget)
        let book = try await Self.sampleBook(fixture, text: SampleText.simplified + Self.slowChapter)
        let slow = Self.textRule(Self.slowPattern, "妈妈", bookID: book.id, isRegex: true)
        fixture.rules.set([slow])
        _ = try await fixture.library.shownChapter(bookID: book.id, index: 3)
        let written = try Data(contentsOf: Self.stalledRulesFile(fixture, book))

        // Another text rule was added before this launch: the rule is tried again.
        fixture.rules.set([slow, Self.textRule("老槐树", "老柳树", bookID: book.id)])
        let next = fixture.relaunched(replacementBudget: Self.shortBudget)
        #expect(await next.stalledRules(bookID: book.id).isEmpty)
        #expect(!Self.hasStalledRulesFile(fixture, book))
        #expect(try await next.chapter(bookID: book.id, index: 1).text.contains("妈妈"))

        // A file that cannot be read says nothing.
        try Data("{".utf8).write(to: Self.stalledRulesFile(fixture, book))
        #expect(await fixture.relaunched(replacementBudget: Self.shortBudget).stalledRules(bookID: book.id).isEmpty)

        // Re-imported: the stall was of the old text, and the new directory has no file.
        fixture.rules.set([slow])
        try written.write(to: Self.stalledRulesFile(fixture, book))
        let third = fixture.relaunched(replacementBudget: Self.shortBudget)
        #expect(await third.stalledRules(bookID: book.id) == [slow.id])
        let updated = SampleText.simplified.replacingOccurrences(of: "井早已干了", with: "井早已枯了")
        _ = try await third.reimport(bookID: book.id, from: try fixture.write(try SampleText.data(updated, .utf8), named: "c.txt"))
        #expect(!Self.hasStalledRulesFile(fixture, book))
        #expect(await third.stalledRules(bookID: book.id).isEmpty)
        #expect(try await third.chapter(bookID: book.id, index: 1).text.contains("妈妈"))
    }

    /// A restyle keeps the book's text and announces nothing, so it keeps the rules left
    /// out of it too (decision 121): the reader and the listening layer hold chapters made
    /// without them, and chapters served afterwards must be of the same text.
    @Test func aRestyleKeepsTheRulesLeftOut() async throws {
        let fixture = try LibraryFixture(replacementBudget: Self.shortBudget)
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        _ = try StyledEPUB.makeOld(fixture, book)
        // 母亲, or a whole line matched in every way it can be cut up before failing.
        let slow = Self.textRule("母亲(?=大概)|(?:[^\n]+)+@", "妈妈", bookID: book.id, isRegex: true)
        fixture.rules.set([slow])
        let library = fixture.library
        let before = try await library.shownChapter(bookID: book.id, index: StyledEPUB.styledIndex)
        #expect(before.content.text.contains("母亲"))
        #expect(await library.stalledRules(bookID: book.id) == [slow.id])

        let gate = ReplacementGate()
        await library.holdReplacements(gate.hold)
        gate.open()
        let seen = Locked<[BookTextChange]>([])
        let changes = await library.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                if case .rulesChanged = change { break }
            }
        }
        let summary = await library.restyleBooks(diagnostics: InMemoryDiagnostics())
        #expect(summary.books == 1 && summary.chapters > 0)

        #expect(await library.stalledRules(bookID: book.id) == [slow.id])
        let after = try await library.shownChapter(bookID: book.id, index: StyledEPUB.styledIndex)
        #expect(after.content.text == before.content.text)
        #expect(after.content.styleRuns.count > before.content.styleRuns.count)
        // The rule was not tried again: nothing was replaced, and nothing was told.
        #expect(gate.replacements == 0)
        fixture.rules.set([slow, ReplacementRule(pattern: "灯", replacement: "燈", bookID: book.id)])
        await library.rulesChanged(bookID: nil)
        await collecting.value
        #expect(seen.value == [.rulesChanged(bookID: book.id)])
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
        let fixture = try LibraryFixture(replacementBudget: Self.shortBudget)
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

        // Too slow to use: nil, and counting leaves nothing out of the book.
        let slow = Self.textRule("娘|(a+)+$", "", bookID: book.id, isRegex: true)
        #expect(await library.matchCount(of: slow, bookID: book.id, chapterIndex: 3) == nil)
        #expect(await library.matchCount(of: slow, bookID: book.id, chapterIndex: 1) == 1)
        #expect(await library.stalledRules(bookID: book.id).isEmpty)
        // Nothing to count in: no such chapter, no such book.
        #expect(await library.matchCount(of: first, bookID: book.id, chapterIndex: 9) == 0)
        #expect(await library.matchCount(of: first, bookID: "another", chapterIndex: 1) == 0)
        // Counting keeps nothing and changes nothing.
        #expect(await library.shownChapters.count == 0)
    }

    /// Decision 121: the editor cancels its question whenever the user types on, and the
    /// count stops with it. Without that a slow expression would go on matching, off the
    /// actor, until its budget was spent, once for every pause in the typing.
    @Test(.timeLimit(.minutes(1))) func aCountIsGivenUpWithItsTask() async throws {
        let fixture = try LibraryFixture(replacementBudget: .seconds(20))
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
        // The count is under way off the actor; its asker goes away.
        counting.cancel()
        gate.open()
        // Not nil, which would say "too slow to use" and is what twenty seconds of matching
        // would end in.
        #expect(await counting.value == 0)
        #expect(clock.now - start < .seconds(10))
        // A count that is canceled before it is asked does no work at all.
        let late = Task { () -> Int? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await library.matchCount(of: slow, bookID: book.id, chapterIndex: 3)
        }
        #expect(await late.value == 0)
        #expect(gate.replacements == 1)
        #expect(await library.stalledRules(bookID: book.id).isEmpty)
    }
}
