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
        // A "显示 + 朗读" rule changes what is spoken, never the display text.
        #expect(chapter.sentences[1].ttsText.contains("庭院"))
        #expect(chapter.text == Self.chapters[1].text)

        await #expect(throws: BookTextError.chapterOutOfRange(2)) { _ = try await source.chapter(bookID: "b", index: 2) }
        await #expect(throws: BookTextError.unknownBook) { _ = try await source.outline(bookID: "x") }
    }

    @Test func changesAreSentToEveryReader() async throws {
        let source = InMemoryBookText()
        source.add(bookID: "b", metadata: BookMetadata(title: "t"), chapters: Self.chapters)
        let changes = await source.changes()
        source.setRules([], bookID: "b")
        source.remove(bookID: "b")
        var seen: [BookTextChange] = []
        for await change in changes {
            seen.append(change)
            if seen.count == 2 { break }
        }
        #expect(seen == [.rulesChanged(bookID: "b"), .bookRemoved(bookID: "b")])
        await #expect(throws: BookTextError.unknownBook) { _ = try await source.chapter(bookID: "b", index: 0) }
    }
}
