import CoreModel
import Foundation
import ListeningShared
import Synchronization
import Testing
@testable import BookLibrary

/// In-book search (PLAN 2 Reader, 10 search): what matches, the snippets, the stream chapter
/// by chapter, the cap, and stopping when the reader stops reading.
@Suite struct SearchTests {
    // MARK: - Matching

    func ranges(_ query: String, in text: String) -> [Range<Int>] {
        TextSearch(query: query)?.matches(in: Array(text.utf16)) ?? []
    }

    @Test func latinLettersAndDigitsMatchWhateverTheirCaseAndWidth() {
        let text = "abc ABC ａｂｃ ＡＢＣ Abc"
        #expect(ranges("abc", in: text) == [0..<3, 4..<7, 8..<11, 12..<15, 16..<19])
        #expect(ranges("ＡＢＣ", in: text).count == 5)
        #expect(ranges("2024", in: "２０２４年和2024年") == [0..<4, 6..<10])
        #expect(ranges("café", in: "CAFÉ和café") == [0..<4, 5..<9])
    }

    @Test func everythingElseIsAPlainSubstring() {
        #expect(ranges("母亲", in: "我看见母亲站在门口，母親没有来。") == [3..<5])
        // Full-width punctuation is not ASCII punctuation, and kana keep their width.
        #expect(ranges(",", in: "天亮了，船靠岸了,") == [8..<9])
        #expect(ranges("ｶ", in: "カｶ") == [1..<2])
    }

    @Test func matchesDoNotOverlap() {
        #expect(ranges("哈哈", in: "哈哈哈哈哈") == [0..<2, 2..<4])
    }

    @Test func aQueryIsTrimmedAndOfWhiteSpaceIsNone() {
        #expect(TextSearch(query: "  \n ") == nil)
        #expect(TextSearch(query: "") == nil)
        #expect(ranges(" 山路 ", in: "走山路。") == [1..<3])
        // Typed decomposed, found composed as the text is stored (NFC).
        #expect(ranges("cafe\u{301}", in: "café") == [0..<4])
    }

    // MARK: - Snippets

    @Test func aSnippetHasTwentyUnitsEachSideOnOneLine() {
        let before = String(repeating: "甲", count: 30)
        let after = String(repeating: "乙", count: 30)
        let text = before + "\n母亲\n" + after
        let units = Array(text.utf16)
        let match = 31..<33
        let snippet = TextSearch.snippet(of: match, in: units)
        // "…", 19 of the units before, the line break as a space, the match, a space, 19 after, "…".
        #expect(snippet.text == "…" + String(repeating: "甲", count: 19) + " 母亲 " + String(repeating: "乙", count: 19) + "…")
        let matched = Array(snippet.text.utf16)[snippet.match]
        #expect(String(decoding: matched, as: UTF16.self) == "母亲")
    }

    @Test func aSnippetAtTheEdgesHasNoEllipsisAndKeepsSurrogatesWhole() {
        let short = Array("母亲来了".utf16)
        #expect(TextSearch.snippet(of: 0..<2, in: short).text == "母亲来了")
        #expect(TextSearch.snippet(of: 0..<2, in: short).match == 0..<2)
        // An emoji right where the context is cut: taken whole, not halved. An image's
        // placeholder is left out.
        let text = String(repeating: "甲", count: 5) + "😀" + String(repeating: "乙", count: 19) + "找到" + "\u{FFFC}尾"
        let units = Array(text.utf16)
        let snippet = TextSearch.snippet(of: 26..<28, in: units)
        #expect(snippet.text == "…😀" + String(repeating: "乙", count: 19) + "找到尾")
        #expect(String(decoding: Array(snippet.text.utf16)[snippet.match], as: UTF16.self) == "找到")
    }

    // MARK: - Through the library

    @Test func aBookIsSearchedChapterByChapter() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt"))
        var hits: [SearchHit] = []
        for try await hit in fixture.library.search(bookID: book.id, query: "母亲") { hits.append(hit) }
        #expect(hits.map(\.chapterIndex) == hits.map(\.chapterIndex).sorted())
        #expect(hits.count == 2)
        for hit in hits {
            let text = try await fixture.library.displayChapter(bookID: book.id, index: hit.chapterIndex).text
            let found = Array(text.utf16)[hit.utf16Range]
            #expect(String(decoding: found, as: UTF16.self) == "母亲")
            #expect(hit.position == TextPosition(chapterIndex: hit.chapterIndex, utf16Offset: hit.utf16Range.lowerBound))
            #expect(hit.snippet.contains("母亲"))
            #expect(!hit.snippet.contains("\n"))
            #expect(hit.chapterTitle == (try await fixture.library.outline(bookID: book.id)).chapters[hit.chapterIndex].title)
        }
        var none: [SearchHit] = []
        for try await hit in fixture.library.search(bookID: book.id, query: "没有这句话") { none.append(hit) }
        #expect(none.isEmpty)
    }

    @Test func aBookThatIsNotThereEndsTheSearch() async throws {
        let fixture = try LibraryFixture()
        await #expect(throws: BookSearchError.text(.unknownBook)) {
            for try await _ in fixture.library.search(bookID: "nobody", query: "母亲") {}
        }
    }

    @Test func theHitsStopAtTheLimitAndSaySo() async throws {
        let chapters = [String(repeating: "啊", count: 700), String(repeating: "啊", count: 700), "啊"]
        let stream = BookLibrary.searchStream(
            query: "啊", outline: { () async throws(BookTextError) in Self.outline(chapters) },
            chapter: { (index: Int) async throws(BookTextError) in ChapterContent(title: "", text: chapters[index]) })
        var hits: [SearchHit] = []
        await #expect(throws: BookSearchError.hitLimitReached(limit: 1_000)) {
            for try await hit in stream { hits.append(hit) }
        }
        #expect(hits.count == BookLibrary.searchHitLimit)
        #expect(hits.last?.chapterIndex == 1)
    }

    /// The reader stops reading after the first hit: the chapter being read is the last one.
    @Test func cancellingStopsTheSearchBeforeTheNextChapter() async throws {
        let chapters = (0..<10).map { "第\($0)章：母亲在门口。" }
        let reads = Mutex<[Int]>([])
        let gate = AsyncGate()
        let stream = BookLibrary.searchStream(
            query: "母亲", outline: { () async throws(BookTextError) in Self.outline(chapters) },
            chapter: { (index: Int) async throws(BookTextError) in
                reads.withLock { $0.append(index) }
                if index == 1 { await gate.wait() }
                return ChapterContent(title: "", text: chapters[index])
            })
        let firstHit = Mutex<SearchHit?>(nil)
        let consumer = Task {
            for try await hit in stream {
                firstHit.withLock { $0 = hit }
            }
        }
        while reads.withLock({ $0 }) != [0, 1] || firstHit.withLock({ $0 }) == nil { await Task.yield() }
        consumer.cancel()
        _ = await consumer.result
        await gate.open()
        // Give a search that went on the chance to read on.
        for _ in 0..<1_000 { await Task.yield() }
        #expect(reads.withLock { $0 } == [0, 1])
        #expect(firstHit.withLock { $0 }?.chapterIndex == 0)
    }

    /// PLAN 2 asks for search in a reader of long books: the test book (2.84M characters)
    /// searched whole. Skipped without it; prints the time.
    @Test(.enabled(if: LocalTestBook.isAvailable))
    func theTestBookIsSearchedWhole() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(LocalTestBook.url)
        let clock = ContinuousClock()
        for query in ["的", "天才", "Z"] {
            let start = clock.now
            var count = 0
            var capped = false
            do {
                for try await _ in fixture.library.search(bookID: book.id, query: query) { count += 1 }
            } catch BookSearchError.hitLimitReached {
                capped = true
            }
            let elapsed = clock.now - start
            print("search '\(query)': \(count) hits\(capped ? " (capped)" : ""), \(elapsed.formatted(.units(allowed: [.milliseconds])))")
            #expect(elapsed < .seconds(30))
        }
    }

    static func outline(_ chapters: [String]) -> BookOutline {
        BookOutline(
            bookID: "book", metadata: BookMetadata(title: "书"), format: .txt, toc: [],
            chapters: chapters.indices.map {
                ChapterOutline(index: $0, title: "第\($0)章", utf16Length: chapters[$0].utf16.count, textHash: "\($0)", isFrontMatter: false)
            })
    }
}

/// A door a task waits at until the test opens it.
actor AsyncGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}
