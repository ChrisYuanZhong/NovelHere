import Foundation
import Testing
import CoreModel
@testable import TXTImport

@Test func fixturesDirectoryIsBundled() throws {
    let url = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("placeholder.txt").path))
}

@Suite struct SizeSplitTests {
    @Test func fileWithoutHeadingsIsSplitAtParagraphBoundaries() throws {
        let paragraphs = Sample.paragraphs(totalLength: 50_000, seed: 11)
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write(paragraphs.map { "　　\($0)\r\n\r\n" }.joined()))

        let chapters = try book.allChapters()
        #expect((8...10).contains(chapters.count))
        // Parts are full paragraphs in order: nothing cut, lost or duplicated.
        #expect(chapters.flatMap { $0.text.split(separator: "\n").map(String.init) } == paragraphs)
        for (index, chapter) in chapters.enumerated() {
            // Parts hold at most splitLength; a short remainder joins the last part instead.
            #expect(chapter.text.utf16.count <= (index == chapters.count - 1 ? 7_500 : 6_000))
            #expect(chapter.text.utf16.count >= 1_500)
            #expect(chapter.title == TXTBook.frontChapterTitle)
            #expect(chapter.styleRuns.isEmpty)
            #expect(!chapter.isFrontMatter)
            #expect(book.chapterInfo(at: index) == .init(
                hasHeading: false, part: index + 1, partCount: chapters.count, level: 0, utf16Length: chapter.text.utf16.count
            ))
        }
        // Every untitled part is reachable from the TOC.
        #expect(book.toc == chapters.indices.map { TOCEntry(title: "", level: 0, chapterIndex: $0) })
    }

    @Test func splitLengthIsConfigurable() throws {
        let text = Sample.rawBody(totalLength: 50_000, seed: 11)
        let directory = try TemporaryDirectory()
        let url = try directory.write(text)
        let small = try TXTBook(url: url, options: .init(splitLength: 2_000, maxChapterLength: 2_000))
        #expect((24...28).contains(small.chapterCount))
        #expect(try small.allChapters().dropLast().allSatisfy { $0.text.utf16.count <= 2_000 })
        // Under the threshold nothing is split at all.
        let whole = try TXTBook(url: url, options: .init(maxChapterLength: 100_000))
        #expect(whole.chapterCount == 1)
        #expect(try whole.chapter(at: 0).text.isIdentical(to: TextNormalizer.normalize(text)))
    }

    @Test func partsFillUpToTheSplitLengthAndAShortRemainderIsMerged() throws {
        let directory = try TemporaryDirectory()
        let options = TXTBook.Options(splitLength: 100, maxChapterLength: 100)
        let paragraph = String(repeating: "字", count: 30)
        func partLengths(_ paragraphs: [String]) throws -> [Int] {
            let book = try TXTBook(url: directory.write(paragraphs.joined(separator: "\n")), options: options)
            return try book.allChapters().map { $0.text.utf16.count }
        }
        // Three 30-unit paragraphs and their two separators fit in 100; a fourth does not.
        #expect(try partLengths(Array(repeating: paragraph, count: 7)) == [92, 92, 30])
        // A remainder under a quarter of the split length joins the previous part.
        #expect(try partLengths(Array(repeating: paragraph, count: 6) + [String(repeating: "末", count: 20)]) == [92, 113])
        // Exactly at the threshold: one chapter, no parts.
        #expect(try partLengths([String(repeating: "字", count: 49), String(repeating: "字", count: 50)]) == [100])
        #expect(try partLengths([String(repeating: "字", count: 50), String(repeating: "字", count: 50)]) == [50, 50])
        // A single paragraph longer than the split length is kept whole while it fits a chapter.
        let custom = TXTBook.Options(splitLength: 100, maxChapterLength: 400)
        let long = try TXTBook(url: directory.write([paragraph, String(repeating: "长", count: 300), paragraph, paragraph].joined(separator: "\n")), options: custom)
        #expect(long.chapterCount == 1)
        let longer = try TXTBook(url: directory.write([paragraph, String(repeating: "长", count: 350), paragraph, paragraph].joined(separator: "\n")), options: custom)
        #expect(try longer.allChapters().map { $0.text.utf16.count } == [30, 350, 61])
    }

    @Test func onlyOverlongChaptersAreSplit() throws {
        let normal = Sample.rawBody(totalLength: 15_000, seed: 21)
        let long = Sample.rawBody(totalLength: 30_000, seed: 22)
        let text = "第一章 寻常\n\(normal)\n第二章 漫长\n\(long)\n第三章 结尾\n\(normal)"
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write(text))

        // Chapter 1 (15k) stays whole; chapter 2 (30k) becomes parts; chapter 3 stays whole.
        let infos = try (0..<book.chapterCount).map { try #require(book.chapterInfo(at: $0)) }
        #expect(infos.first?.partCount == 1)
        #expect(infos.last?.partCount == 1)
        let partCount = book.chapterCount - 2
        #expect((5...6).contains(partCount))
        #expect(infos[1...partCount].map(\.part) == Array(1...partCount))
        #expect(infos[1...partCount].allSatisfy { $0.partCount == partCount && $0.hasHeading })

        // All parts carry the heading as title; only the first shows it and is in the TOC.
        for index in 1...partCount {
            let chapter = try book.chapter(at: index)
            #expect(chapter.title == "第二章 漫长")
            #expect(chapter.text.utf16.count <= (index == partCount ? 7_500 : 6_000))
            if index == 1 {
                #expect(chapter.text.hasPrefix("第二章 漫长\n"))
                #expect(chapter.styleRuns == [.init(range: 0..<6, kind: .heading(level: 1))])
            } else {
                #expect(!chapter.text.contains("第二章"))
                #expect(chapter.styleRuns.isEmpty)
            }
        }
        #expect(book.toc == [
            TOCEntry(title: "第一章 寻常", chapterIndex: 0),
            TOCEntry(title: "第二章 漫长", chapterIndex: 1),
            TOCEntry(title: "第三章 结尾", chapterIndex: partCount + 1),
        ])
        #expect(try book.fullText().isIdentical(to: TextNormalizer.normalize(text)))
    }

    /// The table of contents tells which chapters are later parts, in a headed chapter cut
    /// into parts, in a long untitled opening, and in a file without headings.
    @Test func laterPartsAreToldFromTheTableOfContents() throws {
        let normal = Sample.rawBody(totalLength: 15_000, seed: 21)
        let long = Sample.rawBody(totalLength: 30_000, seed: 22)
        let opening = Sample.rawBody(totalLength: 25_000, seed: 31)
        let directory = try TemporaryDirectory()
        let texts = [
            "第一章 寻常\n\(normal)\n第二章 漫长\n\(long)\n第三章 结尾\n\(normal)",
            "\(opening)\n第一章 迟来的标题\n\(long)\n第二章 又一章\n\(normal)",
            Sample.rawBody(totalLength: 50_000, seed: 11),
        ]
        for (number, text) in texts.enumerated() {
            let book = try TXTBook(url: directory.write(text, named: "book\(number).txt"))
            #expect(book.chapterCount > 3)
            let parts = try (0..<book.chapterCount).map { try #require(book.chapterInfo(at: $0)).part }
            #expect(TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc) == parts.map { $0 > 1 }, "book \(number)")
        }
    }

    @Test func longFrontTextIsSplitAndNotFlaggedAsFrontMatter() throws {
        let text = Sample.rawBody(totalLength: 25_000, seed: 31) + "\n第一章 迟来的标题\n正文。\n"
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write(text))
        let frontParts = book.chapterCount - 1
        #expect(frontParts >= 4)
        #expect(try (0..<frontParts).allSatisfy { try !book.chapter(at: $0).isFrontMatter })
        #expect(book.toc.map(\.title) == Array(repeating: "", count: frontParts) + ["第一章 迟来的标题"])
    }

    @Test func aFileWithoutLineBreaksIsStillCutIntoChapters() throws {
        // 100k characters in one "paragraph".
        let text = Sample.paragraphs(totalLength: 100_000, seed: 41).joined()
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write(text))
        let chapters = try book.allChapters()
        #expect(chapters.count >= 16)
        for chapter in chapters {
            #expect(chapter.text.utf16.count <= 6_000)
            #expect(TextNormalizer.isNormalized(chapter.text))
            // Cuts fall after a sentence end, not mid-sentence.
            let last = try #require(chapter.text.last)
            #expect("。！？”".contains(last))
        }
        #expect(chapters.map(\.text).joined().replacingOccurrences(of: "\n", with: "").isIdentical(to: text))
    }

    @Test func lineEndingStylesGiveTheSameBook() throws {
        let lines = ["第一章 开始", "　　第一段。", "", "　　第二段。", "第二章 继续", "　　第三段。"]
        let directory = try TemporaryDirectory()
        let unix = try TXTBook(url: directory.write(lines.joined(separator: "\n"), named: "unix.txt"))
        let windows = try TXTBook(url: directory.write(lines.joined(separator: "\r\n"), named: "windows.txt"))
        let classicMac = try TXTBook(url: directory.write(lines.joined(separator: "\r"), named: "mac.txt"))
        let unicode = try TXTBook(url: directory.write(lines.joined(separator: "\u{2028}"), named: "unicode.txt"))
        let expected = try unix.allChapters()
        #expect(expected.map(\.text) == ["第一章 开始\n第一段。\n第二段。", "第二章 继续\n第三段。"])
        #expect(try windows.allChapters() == expected)
        #expect(try classicMac.allChapters() == expected)
        #expect(try unicode.allChapters() == expected)
    }
}

/// A novel of about `megabytes` MB when encoded as GB18030: chapters of ~3,000 characters.
private func syntheticNovel(megabytes: Int) -> (text: String, chapterCount: Int) {
    let targetCharacters = megabytes * 580_000
    var text = "《长篇》\n作者：测试员\n\n"
    text.reserveCapacity(targetCharacters * 3)
    var characters = 0
    var chapter = 0
    while characters < targetCharacters {
        chapter += 1
        if chapter % 100 == 1 { text += "第\(chapter / 100 + 1)卷 卷名\(chapter / 100 + 1)\n\n" }
        let body = Sample.rawBody(totalLength: 3_000, seed: UInt64(chapter))
        text += "第\(chapter)章 章节\(chapter)\n\n" + body + "\n"
        characters += body.utf16.count
    }
    return (text, chapter)
}

@Suite(.serialized) struct LargeFileTests {
    @Test func fiveMegabyteFileOpensAndChaptersLoadQuickly() throws {
        let (text, chapterCount) = syntheticNovel(megabytes: 5)
        let data = try #require(text.data(using: TXTEncoding.gb18030))
        #expect(data.count >= 5 * 1_048_576)
        let directory = try TemporaryDirectory()
        let url = try directory.write(data, named: "long.txt")
        let clock = ContinuousClock()

        var opened: TXTBook?
        let openTime = try clock.measure { opened = try TXTBook(url: url) }
        let book = try #require(opened)
        let volumeCount = (chapterCount + 99) / 100
        #expect(book.encoding == TXTEncoding.gb18030)
        #expect(book.chapterCount == 1 + volumeCount + chapterCount)
        #expect(book.toc.count == book.chapterCount)
        #expect(book.toc.last?.title == "第\(chapterCount)章 章节\(chapterCount)")
        #expect(book.toc.last?.level == 1)

        var rng = SplitMix64(seed: 5)
        let indices = (0..<200).map { _ in Int.random(in: 0..<book.chapterCount, using: &rng) }
        var loaded = 0
        var slowest = Duration.zero
        let accessTime = try clock.measure {
            for index in indices {
                let start = clock.now
                let chapter = try book.chapter(at: index)
                slowest = max(slowest, clock.now - start)
                loaded += chapter.text.utf16.count
            }
        }
        #expect(loaded > 0)
        let average = accessTime / indices.count
        print("TXTImport 5 MB GB18030 (\(data.count) bytes, \(book.chapterCount) chapters): open \(openTime), "
            + "random chapter(at:) average \(average), slowest \(slowest)")

        // Generous bounds (debug builds, loaded CI); typical numbers are far lower.
        #expect(openTime < .seconds(30))
        #expect(average < .milliseconds(5))
        #expect(slowest < .milliseconds(100))

        // Spot-check content against an independent normalization of the source.
        let target = "第\(chapterCount)章 章节\(chapterCount)"
        let expectedTail = TextNormalizer.normalize(String(text[text.range(of: target, options: .backwards)!.lowerBound...]))
        #expect(try book.chapter(at: book.chapterCount - 1).text.isIdentical(to: expectedTail))
    }

    @Test func cachedBookReopensWithoutTheSourceBeingDecodedAgain() throws {
        let (text, _) = syntheticNovel(megabytes: 1)
        let data = try #require(text.data(using: TXTEncoding.gb18030))
        let directory = try TemporaryDirectory()
        let url = try directory.write(data, named: "long.txt")
        let options = TXTBook.Options(cacheDirectory: directory.url.appendingPathComponent("cache/book-1"))
        let clock = ContinuousClock()

        var first: TXTBook?, second: TXTBook?
        let firstTime = try clock.measure { first = try TXTBook(url: url, options: options) }
        let secondTime = try clock.measure { second = try TXTBook(url: url, options: options) }
        let fresh = try #require(first), cached = try #require(second)
        print("TXTImport 1 MB with cache directory: first open \(firstTime), reopen from cache \(secondTime)")

        #expect(!fresh.wasLoadedFromCache)
        #expect(cached.wasLoadedFromCache)
        #expect(cached.metadata == fresh.metadata)
        #expect(cached.metadata.author == "测试员")
        #expect(cached.toc == fresh.toc)
        #expect(cached.encoding == TXTEncoding.gb18030)
        #expect(cached.encodingDetection == fresh.encodingDetection)
        #expect(cached.hadInvalidBytes == fresh.hadInvalidBytes)
        #expect(try cached.allChapters() == fresh.allChapters())
        // And both equal a book opened without any cache.
        #expect(try TXTBook(url: url).allChapters() == fresh.allChapters())
    }
}

@Suite struct CacheInvalidationTests {
    private let text = "第一章 开始\n　　第一段。\n第二章 继续\n　　第二段。\n"

    @Test func changedSourceOrOptionsRebuildTheCache() throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write(text)
        var options = TXTBook.Options(cacheDirectory: directory.url.appendingPathComponent("cache"))

        #expect(try !TXTBook(url: url, options: options).wasLoadedFromCache)
        #expect(try TXTBook(url: url, options: options).wasLoadedFromCache)

        // Other rules: the cached chapter index no longer applies.
        options.rules = []
        let unruled = try TXTBook(url: url, options: options)
        #expect(!unruled.wasLoadedFromCache)
        #expect(unruled.chapterCount == 1)
        #expect(try TXTBook(url: url, options: options).wasLoadedFromCache)

        // The file changed on disk.
        try Data((text + "第三章 新增\n　　第三段。\n").utf8).write(to: url)
        let grown = try TXTBook(url: url, options: options)
        #expect(!grown.wasLoadedFromCache)
        #expect(try grown.fullText().hasSuffix("第三章 新增\n第三段。"))

        // A manual encoding is part of the key too.
        options.encoding = .utf8
        #expect(try !TXTBook(url: url, options: options).wasLoadedFromCache)
        #expect(try TXTBook(url: url, options: options).encodingDetection.source == .manual)
    }

    @Test func damagedCacheFilesAreRebuilt() throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write(text)
        let cache = directory.url.appendingPathComponent("cache")
        let options = TXTBook.Options(cacheDirectory: cache)
        let expected = try TXTBook(url: url, options: options).allChapters()

        try Data("not json".utf8).write(to: cache.appendingPathComponent("index.json"))
        let afterBadIndex = try TXTBook(url: url, options: options)
        #expect(!afterBadIndex.wasLoadedFromCache)
        #expect(try afterBadIndex.allChapters() == expected)

        try Data("短".utf8).write(to: cache.appendingPathComponent("text.utf8"))
        let afterBadText = try TXTBook(url: url, options: options)
        #expect(!afterBadText.wasLoadedFromCache)
        #expect(try afterBadText.allChapters() == expected)
        #expect(try TXTBook(url: url, options: options).wasLoadedFromCache)
    }

    @Test func unwritableCacheDirectoryFallsBackToMemory() throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write(text)
        // A regular file where the directory should be.
        let blocked = try directory.write("x", named: "blocked")
        let book = try TXTBook(url: url, options: .init(cacheDirectory: blocked.appendingPathComponent("cache")))
        #expect(!book.wasLoadedFromCache)
        #expect(book.chapterCount == 2)
        #expect(try book.chapter(at: 1).text == "第二章 继续\n第二段。")
    }
}

@Suite struct PositionStabilityTests {
    @Test func positionsAreIdenticalBetweenOpens() throws {
        let (text, _) = syntheticNovel(megabytes: 1)
        let directory = try TemporaryDirectory()
        // The same book in two encodings, opened from memory, into a cache, and from the cache.
        let gbURL = try directory.write(try #require(text.data(using: TXTEncoding.gb18030)), named: "gb.txt")
        let utf16URL = try directory.write(try #require(text.data(using: .utf16LittleEndian)), named: "utf16.txt")
        let cacheOptions = TXTBook.Options(cacheDirectory: directory.url.appendingPathComponent("cache"))
        let books = [
            try TXTBook(url: gbURL),
            try TXTBook(url: gbURL),
            try TXTBook(url: utf16URL),
            try TXTBook(url: gbURL, options: cacheOptions),
            try TXTBook(url: gbURL, options: cacheOptions),
        ]
        #expect(books[4].wasLoadedFromCache)

        let reference = books[0]
        let splitter = SentenceSplitter()
        var rng = SplitMix64(seed: 17)
        let sampled = (0..<25).map { _ in Int.random(in: 0..<reference.chapterCount, using: &rng) }
        for book in books.dropFirst() {
            #expect(book.chapterCount == reference.chapterCount)
            #expect(book.toc == reference.toc)
            for index in sampled {
                let expected = try reference.chapter(at: index)
                let actual = try book.chapter(at: index)
                #expect(actual.text.isIdentical(to: expected.text))
                #expect(actual == expected)
                #expect(StableHash.sha256Hex(actual.text) == StableHash.sha256Hex(expected.text))
                // A stored (chapterIndex, utf16Offset) lands on the same sentence in every open.
                let sentences = splitter.sentences(in: expected.text)
                #expect(splitter.sentences(in: actual.text) == sentences)
                let sentence = try #require(sentences.randomElement(using: &rng))
                #expect(actual.text.substring(utf16Range: sentence.range) == expected.text.substring(utf16Range: sentence.range))
            }
        }
    }

    @Test func tocAnchorsPointAtTheHeading() throws {
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write("前言文字。\n第一卷 起\n第一章 承\n正文。\n"))
        for entry in book.toc where !entry.title.isEmpty {
            let chapter = try book.chapter(at: entry.position.chapterIndex)
            let range = entry.utf16Offset..<(entry.utf16Offset + entry.title.utf16.count)
            #expect(chapter.text.substring(utf16Range: range).map(String.init) == entry.title)
        }
    }
}
