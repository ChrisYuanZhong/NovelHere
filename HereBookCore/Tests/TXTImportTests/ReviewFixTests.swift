import Foundation
import Testing
import CoreModel
@testable import TXTImport

private func isHeading(_ line: String) -> Bool {
    let toc = TXTBook.previewTOC(text: "正文开始之前的一段话。\n\(line)\n接下来的一段话。\n", rules: ChapterRule.defaults)
    return toc.contains { !$0.title.isEmpty }
}

@Suite struct ContentsListTests {
    @Test func aContentsListAtTheTopIsFrontMatterNotChapters() throws {
        let listed = (1...5).map { "第\($0)章 标题\($0)" }
        let chapters = (1...5).map { "第\($0)章 标题\($0)\n　　这是第\($0)章的正文，写了一些话。\n" }
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write("书名\n目录\n" + listed.joined(separator: "\n") + "\n\n" + chapters.joined()))

        #expect(book.toc.map(\.title) == [TXTBook.frontChapterTitle] + listed)
        #expect(book.chapterCount == 6)
        let front = try book.chapter(at: 0)
        #expect(front.isFrontMatter)
        #expect(front.title == TXTBook.frontChapterTitle)
        #expect(front.text == "书名\n目录\n" + listed.joined(separator: "\n"))
        #expect(front.styleRuns.isEmpty)
        for index in 1...5 {
            let chapter = try book.chapter(at: index)
            #expect(!chapter.isFrontMatter)
            #expect(chapter.text == "第\(index)章 标题\(index)\n这是第\(index)章的正文，写了一些话。")
        }
        // Nothing is lost or reordered.
        #expect(try book.fullText() == "书名\n目录\n" + listed.joined(separator: "\n") + "\n" + (1...5).map { "第\($0)章 标题\($0)\n这是第\($0)章的正文，写了一些话。" }.joined(separator: "\n"))
        #expect(book.chapterInfo(at: 0)?.utf16Length == front.text.utf16.count)
    }

    @Test func aLongContentsListIsStillFrontMatter() throws {
        // 300 entries: far more than the usual front-matter length.
        let listed = (1...300).map { "第\($0)章 很长的章节标题\($0)" }
        let body = (1...300).map { "第\($0)章 很长的章节标题\($0)\n正文\($0)。" }
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write(listed.joined(separator: "\n") + "\n" + body.joined(separator: "\n")))
        #expect(book.chapterCount == 301)
        #expect(try book.chapter(at: 0).isFrontMatter)
        #expect(try book.chapter(at: 0).text.utf16.count > TXTBook.frontMatterMaxLength)
        #expect(book.toc.count == 301)
        #expect(try book.chapter(at: 1).text == "第1章 很长的章节标题1\n正文1。")
    }

    @Test func aListInTheMiddleAndVolumeHeadingsAboveChapters() throws {
        // A volume heading directly above a chapter heading is not a list (two bare headings).
        let text = "第一卷 风起\n第一章 少年\n正文一。\n第二卷 云涌\n第二章 远行\n正文二。\n"
        #expect(TXTBook.previewTOC(text: text, rules: ChapterRule.defaults).map(\.title)
            == ["第一卷 风起", "第一章 少年", "第二卷 云涌", "第二章 远行"])

        // A list after real text gets a chapter of its own, flagged.
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write("第一章 少年\n正文一。\n第二章\n第三章\n第四章\n第二章\n正文二。\n"))
        #expect(book.toc.map(\.title) == ["第一章 少年", "", "第二章"])
        #expect(try book.chapter(at: 1).isFrontMatter)
        #expect(try book.chapter(at: 1).text == "第二章\n第三章\n第四章")
        #expect(try !book.chapter(at: 2).isFrontMatter)
    }

    @Test func theIndexSurvivesTheCache() throws {
        let directory = try TemporaryDirectory()
        let file = try directory.write("目录\n第一章\n第二章\n第三章\n第一章\n正文。\n")
        let options = TXTBook.Options(cacheDirectory: directory.url.appendingPathComponent("cache"))
        let first = try TXTBook(url: file, options: options)
        let second = try TXTBook(url: file, options: options)
        #expect(second.wasLoadedFromCache)
        #expect(try second.chapter(at: 0).isFrontMatter)
        #expect(try second.allChapters() == first.allChapters())
    }
}

@Suite struct MoreHeadingShapes {
    @Test(arguments: [
        "第 5 章 旅途", "第 十二 回 夜探", "第5 章", "【第一章】开始", "【第一章 开始】", "《第5章》", "（第三章）归来", "[第12章] 夜雨",
        "第 一 卷 风起", "免费番外1：少年游", "黄雀番外：螳螂", "番外一 上元", "完结感言", "完结感言 写在最后",
        "第一章风起", "第一集团圆", "Chapter 1 The Beginning", "Part I: Dawn", "Book One — Winter",
    ])
    func recognises(_ line: String) {
        #expect(isHeading(line))
    }

    @Test(arguments: [
        "第一集团军向前推进", "第一节课下课后", "第三回合开始了", "第二话不说就走了", "第十章回小说很有意思",
        "番外人都不知道", "他写的番外很好看", "Part I knew was wrong", "Book one sold well",
        "第一章讲的是一个少年离开家乡去远方闯荡的故事", "【他翻到第一章】", "第 5 天", "完结感言我就不写了",
    ])
    func ignores(_ line: String) {
        #expect(!isHeading(line))
    }
}

@Suite struct EncodingGuessTests {
    private func roundTrip(_ text: String, _ encoding: String.Encoding) throws {
        let data = try #require(text.data(using: encoding))
        let detection = TXTEncoding.detect(data)
        #expect(detection.encoding == encoding, "\(detection)")
        #expect(TXTEncoding.decode(data, as: detection.encoding)?.text == text)
    }

    @Test(arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian])
    func utf16WithoutBOMForIndentedShortParagraphs(encoding: String.Encoding) throws {
        // Two U+3000 at the start of every short paragraph, CRLF line ends.
        let dialogue = (0..<400).map { "　　“你来了？”第\($0)个人问。" }.joined(separator: "\r\n")
        try roundTrip(dialogue, encoding)
        let short = (0..<200).map { _ in "　　他点了点头。\r\n　　“好。”" }.joined(separator: "\r\n")
        try roundTrip(short, encoding)
        // U+4E00 is as ordinary as any other character.
        try roundTrip(String(repeating: "一二三四五，", count: 50), encoding)
        try roundTrip(String(repeating: "　　一一一一，一一一。\n", count: 50), encoding)
    }

    @Test func otherEncodingsAreStillNotTakenForUTF16() throws {
        for text in [Sample.simplified, Sample.traditional] {
            #expect(TXTEncoding.detect(try #require(text.data(using: TXTEncoding.gb18030) ?? text.data(using: TXTEncoding.big5))).encoding != .utf16LittleEndian)
        }
        #expect(TXTEncoding.detect(try #require(Sample.simplified.data(using: TXTEncoding.gb18030))).encoding == TXTEncoding.gb18030)
        #expect(TXTEncoding.detect(try #require(Sample.traditional.data(using: TXTEncoding.big5))).encoding == TXTEncoding.big5)
        var rng = SplitMix64(seed: 3)
        let noise = Data((0..<4096).map { _ in UInt8.random(in: 0...255, using: &rng) })
        #expect(TXTEncoding.detectUTF16WithoutBOM(noise) == nil)
        // ASCII is valid UTF-8 long before UTF-16 is considered.
        #expect(TXTEncoding.detect(Data("plain ascii text, even length.".utf8)).encoding == .utf8)
    }

    @Test func aShortUTF8FileCutInsideItsLastCharacterIsStillUTF8() throws {
        for dropped in 1...2 {
            let data = Data("你好，世界".utf8).dropLast(dropped)
            let detection = TXTEncoding.detect(Data(data))
            #expect(detection.encoding == .utf8)
            #expect(detection.source == .heuristic)
            #expect(TXTEncoding.decode(Data(data), as: .utf8)?.text == "你好，世\u{FFFD}")
        }
        // Short legacy text is not pulled over to UTF-8 by this.
        for text in ["你好，世界", "模拟", "第一章 风起"] {
            #expect(TXTEncoding.detect(try #require(text.data(using: TXTEncoding.gb18030))).encoding != .utf8, "\(text)")
        }
    }
}

@Suite struct PlaceholderHygieneTests {
    @Test func objectReplacementCharactersInTheFileAreDropped() throws {
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write("第一章 开始\n这里有一个对象\u{FFFC}替换符。\n\u{FFFC}\n第二章 \u{FFFC}继续\n正文。\n"))
        for chapter in try book.allChapters() {
            #expect(!chapter.text.contains(ChapterContent.attachmentPlaceholder))
            #expect(chapter.attachments.isEmpty)
        }
        #expect(try book.chapter(at: 0).text == "第一章 开始\n这里有一个对象替换符。")
        #expect(book.toc.map(\.title) == ["第一章 开始", "第二章 继续"])
        // The cached text is clean as well.
        let cached = TXTBook.Options(cacheDirectory: directory.url.appendingPathComponent("cache"))
        let file = try directory.write("正文\u{FFFC}一。\n", named: "c.txt")
        _ = try TXTBook(url: file, options: cached)
        #expect(try TXTBook(url: file, options: cached).fullText() == "正文一。")
    }
}
