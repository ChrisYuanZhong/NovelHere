import CoreModel
import Foundation
import ListeningContracts
import ListeningTestSupport
import Testing
import TTSPlanning
@testable import ListeningShared

@Suite struct PreparedChapterTests {
    /// A heading line, then two paragraphs. Written for the test.
    static let text = "第一章 风起\n天色渐渐暗了下来。他推开门，走进院子。\n雨还在下。"
    static let headingRun = ChapterContent.StyleRun(range: 0..<6, kind: .heading(level: 1))

    static func chapter(styleRuns: [ChapterContent.StyleRun] = [headingRun], rules: [ReplacementRule] = []) -> PreparedChapter {
        PreparedChapter(
            bookID: "b", index: 3, content: ChapterContent(title: "第一章 风起", text: text, styleRuns: styleRuns),
            textHash: "h", pipeline: TTSTextPipeline(rules: rules, bookID: "b"))
    }

    @Test func sentencesComeFromTheSplitterAndTheirTextFromThePipeline() {
        let rule = ReplacementRule(pattern: "院子", replacement: "庭院")
        let chapter = Self.chapter(rules: [rule])
        let expected = SentenceSplitter().sentences(in: Self.text)
        #expect(chapter.sentences.map(\.sentence) == expected)
        #expect(chapter.sentences.contains { $0.ttsText.contains("庭院") })
        #expect(chapter.text == Self.text)
        #expect(chapter.index == 3)
    }

    @Test func theLeadingHeadingIsTheTitle() {
        let chapter = Self.chapter()
        #expect(chapter.titleSentences == 0..<1)
        #expect(Self.chapter(styleRuns: []).titleSentences.isEmpty)
        // A heading further down is not the chapter title.
        let later = ChapterContent.StyleRun(range: 7..<16, kind: .heading(level: 2))
        #expect(Self.chapter(styleRuns: [later]).titleSentences.isEmpty)
        // Emphasis at the start is not a heading.
        let emphasis = ChapterContent.StyleRun(range: 0..<6, kind: .emphasis)
        #expect(Self.chapter(styleRuns: [emphasis]).titleSentences.isEmpty)
    }

    @Test func aTitleThatIsNotSpokenIsSkipped() {
        let chapter = Self.chapter()
        let spoken = chapter.sentences(speakingTitle: true)
        let silent = chapter.sentences(speakingTitle: false)
        #expect(spoken == chapter.sentences)
        #expect(!spoken[0].isSkipped)
        #expect(silent[0].isSkipped)
        #expect(silent[0].sentence == spoken[0].sentence)
        #expect(Array(silent.dropFirst()) == Array(spoken.dropFirst()))
    }

    @Test func anOffsetBelongsToItsSentenceOrTheNextOne() {
        let chapter = Self.chapter()
        let ranges = chapter.sentences.map(\.sentence.range)
        #expect(chapter.sentenceIndex(containing: 0) == 0)
        #expect(chapter.sentenceIndex(containing: ranges[1].lowerBound) == 1)
        #expect(chapter.sentenceIndex(containing: ranges[1].upperBound - 1) == 1)
        // The "\n" after the heading belongs to the next sentence.
        #expect(chapter.sentenceIndex(containing: ranges[0].upperBound) == 1)
        #expect(chapter.sentenceIndex(containing: 10_000) == ranges.count - 1)
        let empty = PreparedChapter(
            bookID: "b", index: 0, content: ChapterContent(title: "", text: ""), textHash: "h",
            pipeline: TTSTextPipeline())
        #expect(empty.sentenceIndex(containing: 0) == nil)
        #expect(empty.sentenceIndex(containingStored: 0) == nil)
        #expect(empty.sentenceRange(fromStored: 0, toStored: nil).isEmpty)
        #expect(empty.offsets == .identity(length: 0))
    }

    // MARK: - Stored coordinates (decision 121)

    static let content = ChapterContent(title: "第一章 风起", text: text, styleRuns: [headingRun])

    static func prepared(_ rules: [ReplacementRule]) -> PreparedChapter {
        PreparedChapter(bookID: "b", index: 3, stored: content, textHash: "h", rules: rules)
    }

    static func textRule(_ pattern: String, _ replacement: String, isRegex: Bool = false) -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, isRegex: isRegex, scope: .displayAndTTS, bookID: "b")
    }

    static func range(of part: String) -> Range<Int> {
        let found = text.range(of: part)!
        let lower = text.utf16.distance(from: text.utf16.startIndex, to: found.lowerBound)
        return lower..<lower + part.utf16.count
    }

    @Test func aChapterShownAsStoredHasTheSameSentencesInBothCoordinates() {
        let plain = Self.chapter()
        for chapter in [plain, Self.prepared([]), Self.prepared([Self.textRule("没有", "x"), ReplacementRule(pattern: "院子", replacement: "庭院")])] {
            #expect(chapter.offsets == .identity(length: Self.text.utf16.count))
            #expect(chapter.text == Self.text)
            #expect(chapter.sentences.map(\.sentence) == plain.sentences.map(\.sentence))
            #expect(chapter.sentences.allSatisfy { $0.storedRange == $0.sentence.range })
            for offset in -1...Self.text.utf16.count + 1 {
                #expect(chapter.sentenceIndex(containingStored: offset) == chapter.sentenceIndex(containing: offset))
            }
        }
    }

    @Test func aStoredChapterIsReplacedThenSplitThenSpoken() {
        // A text rule, a pronunciation of what it wrote, and rules that are not this book's.
        let rules = [
            Self.textRule("院子", "后花园。那里一向很安静"), ReplacementRule(pattern: "后花园", replacement: "后院", bookID: "b"),
            ReplacementRule(pattern: "雨", replacement: "雪", scope: .displayAndTTS, bookID: "other"),
        ]
        let chapter = Self.prepared(rules)
        let shown = Self.text.replacingOccurrences(of: "院子", with: "后花园。那里一向很安静")
        #expect(chapter.text == shown)
        #expect(chapter.title == Self.content.title)
        #expect(chapter.textHash == "h")
        #expect(chapter.sentences.map(\.sentence) == SentenceSplitter().sentences(in: shown))
        // The text rule is applied once, to the chapter, not again to each sentence.
        #expect(chapter.sentences.map(\.ttsText).joined().contains("走进后院。"))
        #expect(!chapter.sentences.map(\.ttsText).joined().contains("花园"))
        #expect(chapter.titleSentences == 0..<1)
        // The same as preparing the shown chapter with the book's pipeline.
        let replaced = TextReplacer(rules: rules, bookID: "b").apply(to: Self.content).chapter
        let again = PreparedChapter(
            bookID: "b", index: 3, shown: replaced, textHash: "h", pipeline: PreparedChapter.pipeline(rules: rules, bookID: "b"))
        #expect(again.sentences == chapter.sentences)
        #expect(again.offsets == chapter.offsets)
        #expect(PreparedChapter.preparedSentences(ofStored: Self.content, rules: rules, bookID: "b") == chapter.sentences)

        // The replacement holds a sentence end: two sentences now, both standing for 院子 in
        // the stored text and reaching no further into it than the old sentence did.
        let plain = Self.chapter()
        let replacedRange = Self.range(of: "院子")
        let old = try! #require(plain.sentenceIndex(containing: replacedRange.lowerBound))
        #expect(chapter.sentences.count == plain.sentences.count + 1)
        #expect(chapter.sentences[old].storedRange == plain.sentences[old].sentence.range.lowerBound..<replacedRange.upperBound)
        #expect(chapter.sentences[old + 1].storedRange == replacedRange.lowerBound..<plain.sentences[old].sentence.range.upperBound)
        for index in plain.sentences.indices where index != old {
            let new = index < old ? index : index + 1
            #expect(chapter.sentences[new].storedRange == plain.sentences[index].sentence.range)
        }
        #expect(chapter.storedRange(ofSentences: old..<old + 2) == plain.sentences[old].sentence.range)
        #expect(chapter.storedRange(ofSentences: 0..<chapter.sentences.count) == 0..<Self.text.utf16.count)
        #expect(chapter.storedRange(ofSentences: 2..<2) == nil)
        #expect(chapter.storedRange(ofSentences: 0..<chapter.sentences.count + 1) == nil)
        #expect(chapter.storedOffset(ofSentence: old + 1) == replacedRange.lowerBound)
        #expect(chapter.storedOffset(ofSentence: chapter.sentences.count) == nil)
    }

    /// The reader splits the shown chapter itself and holds only the sentences' stored
    /// ranges (`ChapterTextLoader.sentence(chapter:containingStored:)`): the rule over those
    /// is the chapter's own, so the sentence Stop names (decision 118) is the one the reader
    /// finds, also where a replacement holds a sentence end. The sentence of the place's
    /// shown offset, which the reader took before, is the one before it there.
    @Test func theRuleOverStoredRangesAloneIsTheChaptersOwn() {
        let replacedRange = Self.range(of: "院子")
        let chapter = Self.prepared([Self.textRule("院子", "后花园。那里一向很安静")])
        let ranges = chapter.sentences.map { chapter.offsets.stored(fromShown: $0.sentence.range) }
        #expect(ranges == chapter.sentences.map(\.storedRange))
        for offset in -2...Self.text.utf16.count + 2 {
            #expect(
                PreparedChapter.sentenceIndex(inStoredRanges: ranges, containingStored: offset)
                    == chapter.sentenceIndex(containingStored: offset), "\(offset)")
        }
        #expect(PreparedChapter.sentenceIndex(inStoredRanges: [], containingStored: 0) == nil)
        // Every sentence is found again at its own stored start.
        for index in chapter.sentences.indices {
            #expect(PreparedChapter.sentenceIndex(inStoredRanges: ranges, containingStored: ranges[index].lowerBound) == index)
        }
        let started = chapter.sentenceIndex(containingStored: replacedRange.lowerBound)!
        #expect(chapter.sentenceIndex(containing: chapter.offsets.shown(fromStored: replacedRange.lowerBound)) == started - 1)
    }

    /// The reader's own fixture for it (`ReaderListeningTests`): a replacement across a
    /// sentence end, the shown chapter split as the reader splits it.
    @Test func aSentenceStartedInsideAReplacementIsFoundAtItsStoredStart() {
        // Stored "天色渐渐暗了下来。他推开门走进了院子。", with 下来。他推 (6..<11) shown as 下去。她拉.
        let shown = SentenceSplitter().sentences(in: "天色渐渐暗了下去。她拉开门走进了院子。").map(\.range)
        let map = OffsetMap(replacing: [(stored: 6..<11, shownLength: 5)], storedLength: 19)
        let stored = shown.map { map.stored(fromShown: $0) }
        #expect(shown == [0..<9, 9..<19])
        #expect(stored == [0..<11, 6..<19])
        let found = [0, 5, 6, 10, 18, 100].map { PreparedChapter.sentenceIndex(inStoredRanges: stored, containingStored: $0) }
        #expect(found == [0, 0, 1, 1, 1, 1])
        // The place's shown offset alone is in the sentence before.
        #expect(map.shown(fromStored: 6) == 6)
    }

    @Test func aStoredOffsetBelongsToTheSentenceThatStandsForIt() {
        let plain = Self.chapter()
        let replacedRange = Self.range(of: "院子")
        let chapter = Self.prepared([Self.textRule("院子", "后花园。那里一向很安静")])
        let old = plain.sentenceIndex(containing: replacedRange.lowerBound)!
        // Before the replaced text: the sentence it was in. Inside it: the sentence that
        // starts in the replacement, whose saved place this is (ENG-2), not the one that
        // only ends there. After it: the sentence that goes on from there.
        #expect(chapter.sentenceIndex(containingStored: replacedRange.lowerBound - 1) == old)
        #expect(chapter.sentenceIndex(containingStored: replacedRange.lowerBound) == old + 1)
        #expect(chapter.sentenceIndex(containingStored: replacedRange.lowerBound + 1) == old + 1)
        #expect(chapter.sentenceIndex(containingStored: replacedRange.upperBound) == old + 1)
        #expect(chapter.sentenceIndex(containingStored: 0) == 0)
        #expect(chapter.sentenceIndex(containingStored: -5) == 0)
        #expect(chapter.sentenceIndex(containingStored: 10_000) == chapter.sentences.count - 1)
        // Outside the replaced text, it is the sentence of the shown place the map gives.
        for offset in 0...Self.text.utf16.count where !replacedRange.contains(offset) {
            #expect(
                chapter.sentenceIndex(containingStored: offset)
                    == chapter.sentenceIndex(containing: chapter.offsets.shown(fromStored: offset)), "\(offset)")
        }

        // A deleted paragraph: its offsets belong to the sentence after it; deleted at the
        // end, to the last sentence left.
        let cut = Self.prepared([Self.textRule("^天色.*\\n", "", isRegex: true)])
        #expect(cut.text == "第一章 风起\n雨还在下。")
        let deleted = Self.range(of: "天色渐渐暗了下来。他推开门，走进院子。\n")
        for offset in deleted {
            #expect(cut.sentenceIndex(containingStored: offset) == 1)
        }
        #expect(cut.sentenceIndex(containingStored: deleted.lowerBound - 1) == 1)
        #expect(cut.sentenceIndex(containingStored: deleted.lowerBound - 2) == 0)
        let end = Self.prepared([Self.textRule("\\n雨还在下。", "", isRegex: true)])
        #expect(end.sentenceIndex(containingStored: Self.text.utf16.count - 1) == end.sentences.count - 1)
    }

    @Test func aStoredRangeTakesTheSentencesThatReachIntoIt() {
        let plain = Self.chapter()
        let ranges = plain.sentences.map(\.sentence.range)
        // Shown as stored: those that end after the start and begin before the end.
        #expect(plain.sentenceRange(fromStored: nil, toStored: nil) == 0..<ranges.count)
        #expect(plain.sentenceRange(fromStored: ranges[1].lowerBound, toStored: ranges[2].lowerBound) == 1..<2)
        #expect(plain.sentenceRange(fromStored: ranges[1].lowerBound + 1, toStored: ranges[2].lowerBound + 1) == 1..<3)
        #expect(plain.sentenceRange(fromStored: ranges[1].upperBound, toStored: nil) == 2..<ranges.count)
        #expect(plain.sentenceRange(fromStored: 10_000, toStored: nil) == ranges.count..<ranges.count)
        #expect(plain.sentenceRange(fromStored: ranges[2].lowerBound, toStored: ranges[1].lowerBound) == 2..<2)
        #expect(plain.sentenceRange(fromStored: nil, toStored: 0).isEmpty)

        // A range that starts at a stored place starts with that place's sentence: in
        // replaced text that holds a sentence end, the sentence that starts there (ENG-2). A
        // range that ends in it takes both sentences that stand for it.
        let replacedRange = Self.range(of: "院子")
        let chapter = Self.prepared([Self.textRule("院子", "后花园。那里一向很安静")])
        let old = plain.sentenceIndex(containing: replacedRange.lowerBound)!
        #expect(chapter.sentenceRange(fromStored: replacedRange.lowerBound, toStored: replacedRange.upperBound) == old + 1..<old + 2)
        #expect(chapter.sentenceRange(fromStored: replacedRange.lowerBound + 1, toStored: nil).lowerBound == old + 1)
        #expect(chapter.sentenceRange(fromStored: replacedRange.lowerBound - 1, toStored: replacedRange.upperBound) == old..<old + 2)
        #expect(chapter.sentenceRange(fromStored: nil, toStored: replacedRange.lowerBound + 1).upperBound == old + 2)
        #expect(chapter.sentenceRange(fromStored: nil, toStored: replacedRange.lowerBound).upperBound == old + 1)
        for offset in 0..<Self.text.utf16.count {
            #expect(chapter.sentenceRange(fromStored: offset, toStored: nil).lowerBound == chapter.sentenceIndex(containingStored: offset))
        }
        // Past the last sentence there is nothing to take, though the place is the last sentence's.
        #expect(chapter.sentenceRange(fromStored: Self.text.utf16.count, toStored: nil).isEmpty)
        #expect(
            PreparedChapter.sentenceRange(in: chapter.sentences(speakingTitle: false), fromStored: 0, toStored: nil)
                == 0..<chapter.sentences.count)
    }

    /// ENG-2 (decision 121): what is persisted for a sentence is its stored start, and
    /// looking that start up gives the sentence back, also when the sentence before it
    /// reaches into the same replaced text.
    @Test func aSentencesOwnStoredStartIsThatSentence() {
        func roundTrips(_ chapter: PreparedChapter) {
            let sentences = chapter.sentences
            for index in sentences.indices
            where index == 0 || sentences[index].storedRange.lowerBound != sentences[index - 1].storedRange.lowerBound {
                let start = try! #require(chapter.storedOffset(ofSentence: index))
                #expect(chapter.sentenceIndex(containingStored: start) == index, "\(index)")
                #expect(chapter.sentenceRange(fromStored: start, toStored: nil) == index..<sentences.count, "\(index)")
                // The sentences before a place and those from it on are all of them, once.
                #expect(chapter.sentenceRange(fromStored: nil, toStored: start) == 0..<index, "\(index)")
            }
        }
        // A replacement that holds a sentence end: the second sentence starts inside it.
        let replaced = Self.prepared([Self.textRule("院子", "后花园。那里一向很安静")])
        let old = Self.chapter().sentenceIndex(containing: Self.range(of: "院子").lowerBound)!
        #expect(replaced.sentences[old].storedRange.overlaps(replaced.sentences[old + 1].storedRange))
        roundTrips(replaced)
        roundTrips(Self.chapter())
        roundTrips(Self.prepared([Self.textRule("^天色.*\\n", "", isRegex: true)]))

        // The finding's rule, one paragraph per sentence: saving a place and opening it again
        // stays at the sentence, however often.
        let content = ChapterContent(title: "章", text: "第一句话说完了。第二句话也说完了！第三句话还在说吗？第四句话结束。")
        let split = PreparedChapter(
            bookID: "b", index: 0, stored: content, textHash: "h",
            rules: [Self.textRule("([。！？])([^」\\n])", "$1\n$2", isRegex: true)])
        #expect(split.sentences.count == 4)
        roundTrips(split)
        var place = 3
        for _ in 0..<4 { place = split.sentenceIndex(containingStored: split.storedOffset(ofSentence: place)!)! }
        #expect(place == 3)
        // Its sentences' stored ranges are apart, so a piece's stored range gives back
        // exactly the sentences it was planned for.
        for lower in 0..<4 {
            for upper in lower + 1...4 {
                let range = split.storedRange(ofSentences: lower..<upper)!
                #expect(split.sentenceRange(fromStored: range.lowerBound, toStored: range.upperBound) == lower..<upper)
            }
        }

        // Several sentences that start in one replacement share its stored start: the place
        // is the first of them, not the sentence that only ends there.
        let many = Self.prepared([Self.textRule("院子", "后花园。那里一向很安静。从来没有人来过")])
        let starts = many.sentences.map(\.storedRange.lowerBound)
        let shared = Self.range(of: "院子").lowerBound
        #expect(starts.filter { $0 == shared }.count == 2)
        #expect(many.sentenceIndex(containingStored: shared) == starts.firstIndex(of: shared))
        #expect(many.sentenceIndex(containingStored: shared) == old + 1)
        roundTrips(many)
    }

    @Test func aSilentTitleKeepsItsPlaceInTheStoredText() {
        // The heading is rewritten: its sentence is shorter than the stored heading.
        let chapter = Self.prepared([Self.textRule("第一章 ", "")])
        #expect(chapter.text.hasPrefix("风起\n"))
        #expect(chapter.titleSentences == 0..<1)
        let silent = chapter.sentences(speakingTitle: false)
        #expect(silent[0].isSkipped)
        #expect(silent[0].sentence.range == 0..<2)
        // A deletion at the very start is not part of the first sentence's stored range (the
        // map's point rule gives the first kept character), yet its offsets are that sentence's.
        #expect(silent[0].storedRange == 4..<6)
        #expect((0..<6).allSatisfy { chapter.sentenceIndex(containingStored: $0) == 0 })
        #expect(silent.map(\.storedRange) == chapter.sentences.map(\.storedRange))
    }
}

@Suite struct BookOutlineTests {
    static func outline(frontMatter: Set<Int>, count: Int) -> BookOutline {
        BookOutline(
            bookID: "b", metadata: BookMetadata(title: "t"), format: .epub, toc: [],
            chapters: (0..<count).map {
                ChapterOutline(index: $0, title: "\($0)", utf16Length: 10, textHash: "h\($0)", isFrontMatter: frontMatter.contains($0))
            })
    }

    @Test func listeningGoesOnPastFrontMatterWhenAsked() {
        let outline = Self.outline(frontMatter: [0, 1, 4], count: 6)
        #expect(outline.firstChapterToListen(skippingFrontMatter: true) == 2)
        #expect(outline.firstChapterToListen(skippingFrontMatter: false) == 0)
        #expect(outline.chapterToListen(after: 3, skippingFrontMatter: true) == 5)
        #expect(outline.chapterToListen(after: 3, skippingFrontMatter: false) == 4)
        #expect(outline.chapterToListen(after: 5, skippingFrontMatter: false) == nil)
        #expect(Self.outline(frontMatter: [0], count: 1).firstChapterToListen(skippingFrontMatter: true) == nil)
    }

    @Test func theOutlineOfStoredRowsIsInIndexOrder() {
        let book = BookRecord(
            id: "b", metadata: BookMetadata(title: "t"), format: .txt, sourceFileName: "source.txt", toc: [],
            chapterCount: 2, importedAt: Date(timeIntervalSince1970: 0))
        let chapters = [
            ChapterRecord(bookID: "b", index: 1, title: "二", textByteRange: 3..<6, utf16Length: 1, textHash: "y"),
            ChapterRecord(
                bookID: "b", index: 0, title: "一", textByteRange: 0..<3, utf16Length: 1, textHash: "x", isFrontMatter: true),
        ]
        let outline = BookOutline(book, chapters: chapters)
        #expect(outline.chapters.map(\.index) == [0, 1])
        #expect(outline.chapters[0].isFrontMatter)
        #expect(outline.chapters[1].textHash == "y")
    }
}

@Suite struct InMemoryBookTextTests {
    static let chapters = [
        ChapterContent(title: "序", text: "本书由某某整理。", isFrontMatter: true),
        ChapterContent(title: "第一章", text: "第一章\n他推开门，走进院子。", styleRuns: [.init(range: 0..<3, kind: .heading(level: 1))]),
    ]

    @Test func chaptersArePreparedAsTheLibraryPreparesThem() async throws {
        let source = InMemoryBookText()
        let rule = ReplacementRule(pattern: "院子", replacement: "庭院", scope: .displayAndTTS)
        source.add(bookID: "b", metadata: BookMetadata(title: "t"), chapters: Self.chapters, rules: [rule])

        let outline = try await source.outline(bookID: "b")
        #expect(outline.chapters.map(\.isFrontMatter) == [true, false])
        #expect(outline.chapters[1].textHash == StableHash.sha256Hex(Data(Self.chapters[1].text.utf8)))

        let chapter = try await source.chapter(bookID: "b", index: 1)
        #expect(chapter.titleSentences == 0..<1)
        // Decision 121 ("a 显示 + 朗读 rule changes what is spoken, never the display text"
        // before): a text rule changes what is shown, split and spoken; the hash above and
        // the outline's length stay those of the stored text.
        #expect(chapter.sentences[1].ttsText.contains("庭院"))
        #expect(chapter.text == "第一章\n他推开门，走进庭院。")
        #expect(!chapter.offsets.isIdentity)
        #expect(chapter.textHash == outline.chapters[1].textHash)
        #expect(outline.chapters[1].utf16Length == Self.chapters[1].text.utf16.count)
        let shown = try source.shownChapter(bookID: "b", index: 1)
        #expect(shown.content.text == chapter.text)
        #expect(shown.offsets == chapter.offsets)
        #expect(shown.content.styleRuns == Self.chapters[1].styleRuns)
        // The fake prepares as `PreparedChapter.init(stored:rules:)` does.
        let expected = PreparedChapter(
            bookID: "b", index: 1, stored: Self.chapters[1], textHash: chapter.textHash, rules: [rule])
        #expect(chapter.sentences == expected.sentences)
        #expect(try source.shownChapter(bookID: "b", index: 0) == ShownChapter(stored: Self.chapters[0]))

        await #expect(throws: BookTextError.chapterOutOfRange(2)) { _ = try await source.chapter(bookID: "b", index: 2) }
        await #expect(throws: BookTextError.unknownBook) { _ = try await source.outline(bookID: "x") }
    }

    @Test func changesAreSentToEveryReader() async throws {
        let source = InMemoryBookText()
        source.add(bookID: "b", metadata: BookMetadata(title: "t"), chapters: Self.chapters)
        let changes = await source.changes()
        // Rules that change nothing and a pronunciation say `.rulesChanged`; a text rule
        // coming or going says `.textChanged`, as the library would (`RuleDifference`).
        let spoken = ReplacementRule(pattern: "院子", replacement: "庭院", bookID: "b")
        let text = ReplacementRule(pattern: "院子", replacement: "庭院", scope: .displayAndTTS, bookID: "b")
        source.setRules([], bookID: "b")
        source.setRules([spoken], bookID: "b")
        source.setRules([spoken, text], bookID: "b")
        source.setRules([text], bookID: "b")
        source.setRules([], bookID: "b")
        source.remove(bookID: "b")
        var seen: [BookTextChange] = []
        for await change in changes {
            seen.append(change)
            if seen.count == 6 { break }
        }
        #expect(
            seen == [
                .rulesChanged(bookID: "b"), .rulesChanged(bookID: "b"), .textChanged(bookID: "b"),
                .rulesChanged(bookID: "b"), .textChanged(bookID: "b"), .bookRemoved(bookID: "b"),
            ])
        await #expect(throws: BookTextError.unknownBook) { _ = try await source.chapter(bookID: "b", index: 0) }
    }
}
