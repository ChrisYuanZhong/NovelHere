import CoreModel
import EPUBImport
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSPlanning
import TXTImport
@testable import BookLibrary

@Suite struct ServingTests {
    @Test func chaptersAreTheConvertedOnesWithTheirSentencesAndTTSText() async throws {
        let fixture = try LibraryFixture()
        let rules = [ReplacementRule(pattern: "母亲", replacement: "妈妈")]
        fixture.rules.set(rules)
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt")
        let book = try await fixture.importNew(url)
        let reference = try TXTBook(url: url)
        let outline = try await fixture.library.outline(bookID: book.id)

        for index in 0..<reference.chapterCount {
            let content = try reference.chapter(at: index)
            let served = try await fixture.library.chapter(bookID: book.id, index: index)
            let expected = PreparedChapter(
                bookID: book.id, index: index, content: content, textHash: StableHash.sha256Hex(content.text),
                pipeline: PreparedChapter.pipeline(rules: rules, bookID: book.id))
            #expect(served.text == content.text)
            #expect(served.title == content.title)
            #expect(served.isFrontMatter == content.isFrontMatter)
            #expect(served.textHash == outline.chapters[index].textHash)
            #expect(served.textHash == expected.textHash)
            #expect(served.sentences == expected.sentences)
            #expect(served.titleSentences == expected.titleSentences)
        }
        let chapter = try await fixture.library.chapter(bookID: book.id, index: 1)
        #expect(chapter.sentences.contains { $0.ttsText.contains("妈妈") })
        #expect(chapter.text.contains("母亲"))
    }

    @Test func sentencesAndTTSTextAreStableAcrossCallsAndLaunches() async throws {
        let fixture = try LibraryFixture()
        fixture.rules.set([ReplacementRule(pattern: "山路", replacement: "山道")])
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        let first = try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
        let second = try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
        let relaunched = try await fixture.relaunched(cacheBudgetBytes: 0)
            .chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
        for other in [second, relaunched] {
            #expect(other.sentences == first.sentences)
            #expect(other.text == first.text)
            #expect(other.textHash == first.textHash)
            #expect(other.titleSentences == first.titleSentences)
        }
        #expect(first.titleSentences == 0..<1)
        #expect(first.sentences.contains { $0.ttsText.contains("山道") })
    }

    @Test func aTextFileThatChangedIsNotServed() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        let chapters = try fixture.database.books.chapters(bookID: book.id)
        let textURL = fixture.directory(of: book.id).appendingPathComponent("text.utf8")
        var text = try Data(contentsOf: textURL)
        // One byte inside chapter 1: its hash no longer matches; the others still do.
        text[chapters[1].textByteRange.lowerBound + 3] ^= 0x01
        try text.write(to: textURL)

        let library = fixture.relaunched()
        await #expect(throws: BookTextError.textUnavailable) { try await library.chapter(bookID: book.id, index: 1) }
        await #expect(throws: BookTextError.textUnavailable) { try await library.displayChapter(bookID: book.id, index: 1) }
        _ = try await library.chapter(bookID: book.id, index: 2)

        try FileManager.default.removeItem(at: textURL)
        let withoutText = fixture.relaunched()
        await #expect(throws: BookTextError.textUnavailable) { try await withoutText.chapter(bookID: book.id, index: 0) }
    }

    @Test func unknownBooksAndChaptersAreTold() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        let library = fixture.library
        await #expect(throws: BookTextError.unknownBook) { try await library.outline(bookID: "none") }
        await #expect(throws: BookTextError.unknownBook) { try await library.chapter(bookID: "none", index: 0) }
        await #expect(throws: BookTextError.unknownBook) { try await library.displayChapter(bookID: "none", index: 0) }
        await #expect(throws: BookTextError.chapterOutOfRange(3)) { try await library.chapter(bookID: book.id, index: 3) }
        await #expect(throws: BookTextError.chapterOutOfRange(-1)) { try await library.chapter(bookID: book.id, index: -1) }
    }

    @Test func anUnreadableCatalogIsAStorageError() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        fixture.catalog.setFailing([.read])
        let library = fixture.library
        await #expect(throws: BookTextError.storage) { try await library.outline(bookID: book.id) }
        await #expect(throws: BookTextError.storage) { try await library.chapter(bookID: book.id, index: 0) }
        await #expect(throws: BookTextError.storage) { try await library.resource(bookID: book.id, named: "x") }
    }

    @Test func aFewTextFilesStayMapped() async throws {
        let fixture = try LibraryFixture()
        var ids: [String] = []
        for number in 0...BookLibrary.mappedBookLimit {
            let text = SampleText.simplified + "\n\n第三章 第\(number)本\n这是第\(number)本书。"
            ids.append(try await fixture.importNew(try fixture.write(try SampleText.data(text, .utf8), named: "\(number).txt")).id)
        }
        for id in ids {
            _ = try await fixture.library.displayChapter(bookID: id, index: 0)
        }
        #expect(await fixture.library.mappedTexts.keys == Set(ids.suffix(BookLibrary.mappedBookLimit)))
    }

    /// The import runs off the actor: while it waits inside its progress handler, a chapter
    /// request for another book is answered.
    @Test func chapterRequestsAreAnsweredWhileAnImportRuns() async throws {
        let fixture = try LibraryFixture()
        let library = fixture.library
        let first = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        let url = try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub"))
        let answered = Locked<Bool?>(nil)
        let bookID = first.id
        _ = try await library.importBook(from: url) { report in
            guard report.stage == .converting, report.convertedChapters == 1 else { return }
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                _ = try? await library.chapter(bookID: bookID, index: 1)
                semaphore.signal()
            }
            let result = semaphore.wait(timeout: .now() + 10)
            answered.set(result == .success)
        }
        #expect(answered.value == true)
    }
}

@Suite struct RuleTests {
    static func sampleBook(_ fixture: LibraryFixture) async throws -> BookRecord {
        try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
    }

    /// Decision 121: a text rule changes what is shown and split, never what is stored.
    @Test func aTextRuleChangesTheShownTextAndSaysTextChanged() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let library = fixture.library
        let outline = try await library.outline(bookID: book.id)
        let before = try await library.chapter(bookID: book.id, index: 1)
        #expect(before.offsets.isIdentity)
        #expect(before.sentences.allSatisfy { $0.storedRange == $0.sentence.range })

        fixture.rules.set([ReplacementRule(pattern: "母亲", replacement: "我的老母亲", scope: .displayAndTTS, bookID: book.id)])
        // Until told, the library keeps what it prepared.
        #expect(try await library.chapter(bookID: book.id, index: 1).sentences == before.sentences)

        let changes = await library.changes()
        await library.rulesChanged(bookID: nil)
        #expect(await firstChange(of: changes) == .textChanged(bookID: book.id))

        let after = try await library.chapter(bookID: book.id, index: 1)
        #expect(after.text == before.text.replacingOccurrences(of: "母亲", with: "我的老母亲"))
        #expect(after.sentences.contains { $0.ttsText.contains("我的老母亲") })
        #expect(after.sentences.map(\.sentence.range) != before.sentences.map(\.sentence.range))
        // What is stored stays: the hash, the outline, and where each sentence is in the
        // stored text.
        #expect(after.textHash == before.textHash)
        #expect(try await library.outline(bookID: book.id) == outline)
        #expect(after.sentences.count == before.sentences.count)
        let match = try #require(before.text.utf16Range(of: "母亲"))
        for (new, old) in zip(after.sentences, before.sentences) {
            // The sentence that holds the replacement covers the replaced text whole; the
            // others are where they were.
            #expect(new.storedRange == old.sentence.range)
            #expect(after.offsets.stored(fromShown: new.sentence.range) == new.storedRange)
        }
        // The one edit is the smallest that makes the replacement: 母亲 is kept, so only its
        // first character, which takes 我的老 before it, is replaced.
        #expect(after.offsets.edits.map(\.stored) == [match.lowerBound..<match.lowerBound + 1])
        #expect(after.offsets.storedLength == before.text.utf16.count)
        #expect(after.offsets.shownLength == after.text.utf16.count)
        #expect(after.sentenceIndex(containingStored: match.lowerBound) == before.sentenceIndex(containing: match.lowerBound))
        #expect(fixture.rules.loads == 2)
    }

    @Test func aPronunciationRuleChangesOnlyTTSTextAndSaysRulesChanged() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let library = fixture.library
        let before = try await library.chapter(bookID: book.id, index: 1)
        #expect(!before.sentences.contains { $0.ttsText.contains("妈妈") })

        fixture.rules.set([ReplacementRule(pattern: "母亲", replacement: "妈妈", scope: .ttsOnly, bookID: book.id)])
        let changes = await library.changes()
        await library.rulesChanged(bookID: book.id)
        #expect(await firstChange(of: changes) == .rulesChanged(bookID: book.id))

        let after = try await library.chapter(bookID: book.id, index: 1)
        #expect(after.sentences.contains { $0.ttsText.contains("妈妈") })
        // Sentences and shown text stay: a pronunciation never shifts anything.
        #expect(after.sentences.map(\.sentence) == before.sentences.map(\.sentence))
        #expect(after.sentences.map(\.storedRange) == before.sentences.map(\.storedRange))
        #expect(after.text == before.text)
        #expect(after.offsets.isIdentity)
        #expect(try await library.displayChapter(bookID: book.id, index: 1).text == before.text)
        #expect(fixture.rules.loads == 2)
    }

    @Test func aGlobalTextRuleSaysTextChangedForEveryBook() async throws {
        let fixture = try LibraryFixture()
        let first = try await Self.sampleBook(fixture)
        let second = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        let library = fixture.library
        _ = try await library.chapter(bookID: first.id, index: 1)
        _ = try await library.chapter(bookID: second.id, index: SampleEPUB.firstChapterIndex)

        fixture.rules.set([ReplacementRule(pattern: "山路", replacement: "山道", scope: .displayAndTTS)])
        let changes = await library.changes()
        // The hint names one book; the rules say every book.
        await library.rulesChanged(bookID: first.id)
        #expect(await firstChange(of: changes) == .textChanged(bookID: nil))
        #expect(await library.preparedChapters.count == 0)
        let chapter = try await library.chapter(bookID: second.id, index: SampleEPUB.firstChapterIndex)
        #expect(chapter.text.contains("山道"))
        #expect(!chapter.text.contains("山路"))

        // A global pronunciation: every book again, but only its TTS text.
        fixture.rules.set([
            ReplacementRule(pattern: "山路", replacement: "山道", scope: .displayAndTTS),
            ReplacementRule(pattern: "竹篓", replacement: "篮子"),
        ])
        let more = await library.changes()
        await library.rulesChanged(bookID: nil)
        #expect(await firstChange(of: more) == .rulesChanged(bookID: nil))
        #expect(await library.preparedChapters.count == 0)
        #expect(await library.shownChapters.count == 1)
    }

    /// Was `rulesChangedForAllBooksDropsEveryBook`, which told the library of changes that
    /// were none and set the rules after telling it. Decision 121: the library loads the
    /// rules when told and drops the books the change concerns, so the rules are set first.
    @Test func aRuleChangeDropsOnlyTheBooksItConcerns() async throws {
        let fixture = try LibraryFixture()
        let first = try await Self.sampleBook(fixture)
        let second = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        let library = fixture.library
        let secondKey = ChapterKey(bookID: second.id, chapterIndex: SampleEPUB.firstChapterIndex)
        _ = try await library.chapter(bookID: first.id, index: 1)
        _ = try await library.chapter(bookID: second.id, index: SampleEPUB.firstChapterIndex)

        let ownRule = ReplacementRule(pattern: "母亲", replacement: "妈妈", bookID: first.id)
        fixture.rules.set([ownRule])
        await library.rulesChanged(bookID: nil)
        #expect(await library.preparedChapters.keys == [secondKey])

        fixture.rules.set([ownRule, ReplacementRule(pattern: "山路", replacement: "山道")])
        _ = try await library.chapter(bookID: first.id, index: 1)
        await library.rulesChanged(bookID: nil)
        #expect(await library.preparedChapters.count == 0)
        let chapter = try await library.chapter(bookID: second.id, index: SampleEPUB.firstChapterIndex)
        #expect(chapter.sentences.contains { $0.ttsText.contains("山道") })
    }

    /// A rule that is not in effect (disabled, another book's) changes no book: nothing is
    /// dropped and nothing is announced.
    @Test func aChangeThatLeavesTheRulesInEffectSaysNothing() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let library = fixture.library
        let rule = ReplacementRule(pattern: "母亲", replacement: "妈妈", scope: .displayAndTTS, bookID: book.id)
        fixture.rules.set([rule])
        let before = try await library.chapter(bookID: book.id, index: 1)
        let kept = await library.shownChapters.keys

        let changes = await library.changes()
        var disabled = ReplacementRule(pattern: "船", replacement: "舟", scope: .displayAndTTS, bookID: book.id)
        disabled.isEnabled = false
        var renewed = rule
        renewed.id = UUID()
        fixture.rules.set([disabled, renewed])
        await library.rulesChanged(bookID: nil)
        #expect(await library.preparedChapters.keys == [ChapterKey(bookID: book.id, chapterIndex: 1)])
        #expect(await library.shownChapters.keys == kept)
        #expect(try await library.chapter(bookID: book.id, index: 1).sentences == before.sentences)

        // The first thing said is about the next change, which is one.
        fixture.rules.set([])
        await library.rulesChanged(bookID: nil)
        #expect(await firstChange(of: changes) == .textChanged(bookID: book.id))
    }

    /// Rules that cannot be read after a change: nothing made under the old ones is served.
    @Test func aRuleChangeThatCannotBeLoadedDropsEverything() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let library = fixture.library
        fixture.rules.set([ReplacementRule(pattern: "母亲", replacement: "妈妈", scope: .displayAndTTS)])
        _ = try await library.chapter(bookID: book.id, index: 1)

        fixture.rules.setFailing(true)
        let changes = await library.changes()
        await library.rulesChanged(bookID: nil)
        #expect(await firstChange(of: changes) == .textChanged(bookID: nil))
        #expect(await library.preparedChapters.count == 0)
        #expect(await library.shownChapters.count == 0)
        await #expect(throws: BookTextError.storage) { try await library.chapter(bookID: book.id, index: 1) }

        fixture.rules.setFailing(false)
        #expect(try await library.chapter(bookID: book.id, index: 1).text.contains("妈妈"))
    }

    /// Changes told one right after the other are applied in that order, each with a load
    /// of its own: the library ends with the last rules, and says each change once.
    @Test func ruleChangesAreAppliedOneAtATime() async throws {
        let fixture = try LibraryFixture()
        let book = try await Self.sampleBook(fixture)
        let library = fixture.library
        _ = try await library.chapter(bookID: book.id, index: 1)
        let loads = fixture.rules.loads

        let seen = Locked<[BookTextChange]>([])
        let changes = await library.changes()
        let collecting = Task {
            for await change in changes {
                seen.set(seen.value + [change])
                if seen.value.count == 2 { break }
            }
        }
        fixture.rules.set([ReplacementRule(pattern: "母亲", replacement: "妈妈", scope: .displayAndTTS, bookID: book.id)])
        async let one: Void = library.rulesChanged(bookID: nil)
        async let two: Void = library.rulesChanged(bookID: nil)
        async let three: Void = library.rulesChanged(bookID: nil)
        _ = await (one, two, three)
        #expect(fixture.rules.loads == loads + 3)
        #expect(try await library.chapter(bookID: book.id, index: 1).text.contains("妈妈"))

        fixture.rules.set([])
        await library.rulesChanged(bookID: nil)
        await collecting.value
        #expect(seen.value == [.textChanged(bookID: book.id), .textChanged(bookID: book.id)])
    }

    @Test func rulesAreLoadedOnce() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        for index in 0..<book.chapterCount {
            _ = try await fixture.library.chapter(bookID: book.id, index: index)
        }
        #expect(fixture.rules.loads == 1)
    }

    @Test func noChapterIsServedWithoutTheUsersRules() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        fixture.rules.set([ReplacementRule(pattern: "母亲", replacement: "妈妈")])
        fixture.rules.setFailing(true)
        await #expect(throws: BookTextError.storage) { try await fixture.library.chapter(bookID: book.id, index: 1) }
        // Decision 121: the shown text is made with the rules too ("the display text needs
        // no rules" before); only the stored content needs none.
        await #expect(throws: BookTextError.storage) { try await fixture.library.displayChapter(bookID: book.id, index: 1) }
        await #expect(throws: BookTextError.storage) { try await fixture.library.shownChapter(bookID: book.id, index: 1) }
        #expect(try await fixture.library.storedContent(bookID: book.id, index: 1).text.contains("母亲"))

        fixture.rules.setFailing(false)
        let chapter = try await fixture.library.chapter(bookID: book.id, index: 1)
        #expect(chapter.sentences.contains { $0.ttsText.contains("妈妈") })
    }

    @Test func rulesLoadedAcrossAChangeAreLoadedAgain() async throws {
        let rules = GatedRules()
        let fixture = try LibraryFixture(ruleSource: rules)
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        let library = fixture.library

        let request = Task { try await library.chapter(bookID: book.id, index: 1) }
        var started = rules.started.makeAsyncIterator()
        await started.next()
        // The first load has read the old (empty) rules and not returned yet.
        rules.set([ReplacementRule(pattern: "母亲", replacement: "妈妈")])
        await library.rulesChanged(bookID: nil)
        rules.open()

        let chapter = try await request.value
        #expect(chapter.sentences.contains { $0.ttsText.contains("妈妈") })
        #expect(rules.loads == 2)
    }
}

@Suite struct ChapterCacheTests {
    /// Chapters 2 and 3 of the sample are the same size.
    static let a = SampleEPUB.firstChapterIndex + 1, b = a + 1, c = a + 2

    func importSample(_ fixture: LibraryFixture) async throws -> BookRecord {
        try await fixture.importNew(try SampleEPUB.builder(chapterCount: 5).write(to: fixture.directory.input.appendingPathComponent("a.epub")))
    }

    func cost(of index: Int, in fixture: LibraryFixture, bookID: String) async throws -> Int {
        PreparedChapterCost.bytes(of: try await fixture.relaunched().chapter(bookID: bookID, index: index))
    }

    @Test func theLeastRecentlyUsedChapterGoesFirstAndTheBudgetHolds() async throws {
        let sizing = try LibraryFixture()
        let book = try await importSample(sizing)
        let cost = try await cost(of: Self.a, in: sizing, bookID: book.id)
        #expect(try await self.cost(of: Self.b, in: sizing, bookID: book.id) == cost)
        #expect(try await self.cost(of: Self.c, in: sizing, bookID: book.id) == cost)

        let library = sizing.relaunched(cacheBudgetBytes: 2 * cost)
        _ = try await library.chapter(bookID: book.id, index: Self.a)
        _ = try await library.chapter(bookID: book.id, index: Self.b)
        _ = try await library.chapter(bookID: book.id, index: Self.a)
        _ = try await library.chapter(bookID: book.id, index: Self.c)
        let cache = await library.preparedChapters
        #expect(cache.keys == [ChapterKey(bookID: book.id, chapterIndex: Self.a), ChapterKey(bookID: book.id, chapterIndex: Self.c)])
        #expect(cache.totalCost == 2 * cost)

        // Every chapter of the book, twice: never over the budget.
        for index in Array(0..<book.chapterCount) + Array(0..<book.chapterCount) {
            _ = try await library.chapter(bookID: book.id, index: index)
            #expect(await library.preparedChapters.totalCost <= 2 * cost)
        }
    }

    /// A single-file EPUB's one chapter can cost more than the whole budget: it is kept
    /// alone, not prepared again (split, its TTS text made, its hash checked) per request.
    @Test func aChapterOverTheWholeBudgetIsKeptAlone() async throws {
        let sizing = try LibraryFixture()
        let book = try await importSample(sizing)
        let cost = try await cost(of: Self.a, in: sizing, bookID: book.id)
        let library = sizing.relaunched(cacheBudgetBytes: cost - 1)
        _ = try await library.chapter(bookID: book.id, index: Self.b)
        let chapter = try await library.chapter(bookID: book.id, index: Self.a)
        #expect(!chapter.sentences.isEmpty)
        #expect(await library.preparedChapters.keys == [ChapterKey(bookID: book.id, chapterIndex: Self.a)])
        sizing.catalog.setFailing([.read])
        #expect(try await library.chapter(bookID: book.id, index: Self.a).sentences == chapter.sentences)
    }

    /// A running download asks for the outline once per stored piece: it is kept, and
    /// dropped when the rows change.
    @Test func theOutlineIsKeptUntilTheBookChanges() async throws {
        let fixture = try LibraryFixture()
        let book = try await importSample(fixture)
        let outline = try await fixture.library.outline(bookID: book.id)
        fixture.catalog.setFailing([.read])
        #expect(try await fixture.library.outline(bookID: book.id) == outline)
        fixture.catalog.setFailing([])

        let shorter = try fixture.write(try SampleEPUB.builder(chapterCount: 3).archiveData(), named: "b.epub")
        let replaced = try await fixture.library.reimport(bookID: book.id, from: shorter)
        #expect(replaced.chapterCount != book.chapterCount)
        #expect(try await fixture.library.outline(bookID: book.id) == BookOutline(replaced, chapters: fixture.catalog.chapterSummaries(bookID: book.id)))

        try await fixture.library.deleteBook(id: book.id)
        await #expect(throws: BookTextError.unknownBook) { try await fixture.library.outline(bookID: book.id) }
    }

    @Test func aCachedChapterIsServedWithoutReadingTheRowsAgain() async throws {
        let fixture = try LibraryFixture()
        let book = try await importSample(fixture)
        let first = try await fixture.library.chapter(bookID: book.id, index: Self.a)
        fixture.catalog.setFailing([.read])
        let again = try await fixture.library.chapter(bookID: book.id, index: Self.a)
        #expect(again.sentences == first.sentences)
    }

    @Test func theCostCountsTextSentencesAndTTSText() {
        let text = "第一章 风起\n天色渐渐暗了下来。他推开门，走进院子。\n雨还在下。"
        let content = ChapterContent(title: "第一章 风起", text: text)
        let plain = PreparedChapter(bookID: "b", index: 0, content: content, textHash: "h", pipeline: TTSTextPipeline())
        let longer = PreparedChapter(
            bookID: "b", index: 0, content: content, textHash: "h",
            pipeline: TTSTextPipeline(rules: [ReplacementRule(pattern: "院子", replacement: "很大很大的院子")]))
        let header = PreparedChapterCost.heapStringHeader
        let sentenceBytes = plain.sentences.reduce(0) { total, sentence in
            let tts = sentence.ttsText.utf8.count
            return total + MemoryLayout<TTSSentence>.stride + (tts > 15 ? tts + header : 0)
                + (sentence.hash == nil ? 0 : PreparedChapterCost.hashBytes)
        }
        let strings = text.utf8.count + header + content.title.utf8.count + header
        #expect(PreparedChapterCost.bytes(of: plain) == strings + sentenceBytes)
        #expect(PreparedChapterCost.bytes(of: longer) > PreparedChapterCost.bytes(of: plain))
    }
}

@Suite struct RecentlyUsedTests {
    @Test func evictsTheLeastRecentlyUsedWithinTheBudget() {
        var cache = RecentlyUsed<String, Int>(budget: 10)
        cache.insert(1, for: "a", cost: 4)
        cache.insert(2, for: "b", cost: 4)
        #expect(cache.value(for: "a") == 1)
        cache.insert(3, for: "c", cost: 4)
        #expect(cache.keys == ["a", "c"])
        #expect(cache.totalCost == 8)
        // Replacing a value replaces its cost.
        cache.insert(4, for: "a", cost: 6)
        #expect(cache.keys == ["a", "c"])
        #expect(cache.totalCost == 10)
        #expect(cache.value(for: "a") == 4)
        cache.removeAll { $0 == "a" }
        #expect(cache.keys == ["c"])
        #expect(cache.totalCost == 4)
        cache.removeValue(for: "c")
        #expect(cache.count == 0)
        #expect(cache.totalCost == 0)
    }

    @Test func aValueOverTheWholeBudgetIsKeptAlone() {
        var cache = RecentlyUsed<String, Int>(budget: 10)
        cache.insert(1, for: "a", cost: 4)
        cache.insert(2, for: "b", cost: 4)
        cache.insert(3, for: "big", cost: 11)
        #expect(cache.keys == ["big"])
        #expect(cache.totalCost == 11)
        #expect(cache.value(for: "big") == 3)
        // The next value pushes it out.
        cache.insert(4, for: "c", cost: 1)
        #expect(cache.keys == ["c"])
        #expect(cache.totalCost == 1)
    }
}
