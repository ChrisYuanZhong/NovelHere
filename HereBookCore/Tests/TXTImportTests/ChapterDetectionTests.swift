import Foundation
import Testing
import CoreModel
@testable import TXTImport

/// A web novel the way it usually arrives: title block, blurb, 楔子, volumes, chapters numbered
/// in Chinese and Arabic numerals, 番外 and 后记, with heading look-alikes in the body.
private let novel = """
《山海行》
作者：青衫客
内容简介：少年自小镇而出，行走山海之间。

楔子

　　很多年以后，他仍然记得那个下雪的夜晚。

第一卷 少年初长成

第一章 惊蛰

　　夜色深沉，少年站在山巅之上。
　　他翻开那本旧书，看到扉页上写着“第一章 惊蛰”几个字，便想起了先生。
　　第一章的内容很精彩，他这样想着，又往下读了几页。
　　第二天，他们出发了。

第2章 小镇

　　小镇不大，只有一条街。先生说过：书里的第三章 最难读懂。

　　第三章　雨夜

　　雨下了一整夜。

第二卷 山水有相逢

第一百零一章 远游
　　他走了很远的路。
第102回 归来
　　他又回来了。

番外 春日宴
　　那年春天，桃花开得正好。
番外一：旧事
　　旧事不必再提。

后记

　　写完这本书，用了三年。
"""

private func titles(_ toc: [TOCEntry]) -> [String] { toc.map(\.title) }

/// Whether `line`, placed between body paragraphs, becomes a heading under the default rules.
private func isHeading(_ line: String, rules: [ChapterRule] = ChapterRule.defaults) -> Bool {
    let toc = TXTBook.previewTOC(text: "正文开始之前的一段话。\n\(line)\n接下来的一段话。\n", rules: rules)
    return toc.contains { !$0.title.isEmpty }
}

@Suite struct NovelChapterTests {
    let directory: TemporaryDirectory
    let book: TXTBook

    init() throws {
        directory = try TemporaryDirectory()
        book = try TXTBook(url: directory.write(novel, named: "山海行.txt"))
    }

    @Test func findsExactlyTheRealHeadings() {
        #expect(titles(book.toc) == [
            TXTBook.frontChapterTitle,
            "楔子",
            "第一卷 少年初长成",
            "第一章 惊蛰",
            "第2章 小镇",
            "第三章 雨夜",
            "第二卷 山水有相逢",
            "第一百零一章 远游",
            "第102回 归来",
            "番外 春日宴",
            "番外一：旧事",
            "后记",
        ])
        #expect(book.chapterCount == book.toc.count)
        #expect(book.toc.map(\.chapterIndex) == Array(0..<book.chapterCount))
        #expect(book.toc.allSatisfy { $0.utf16Offset == 0 })
    }

    @Test func volumesAreLevelZeroAndTheirChaptersLevelOne() {
        // Front text and 楔子 come before any volume, so they are not nested.
        #expect(book.toc.map(\.level) == [0, 0, 0, 1, 1, 1, 0, 1, 1, 1, 1, 1])
    }

    @Test func bodyLinesThatMentionAChapterStayInTheBody() throws {
        let first = try book.chapter(at: 3)
        #expect(first.title == "第一章 惊蛰")
        #expect(first.text == """
        第一章 惊蛰
        夜色深沉，少年站在山巅之上。
        他翻开那本旧书，看到扉页上写着“第一章 惊蛰”几个字，便想起了先生。
        第一章的内容很精彩，他这样想着，又往下读了几页。
        第二天，他们出发了。
        """)
        let second = try book.chapter(at: 4)
        #expect(second.text.contains("书里的第三章 最难读懂。"))
    }

    @Test func headingIsTheFirstParagraphWithAHeadingRun() throws {
        for index in 1..<book.chapterCount {
            let chapter = try book.chapter(at: index)
            let level = try #require(book.chapterInfo(at: index)).level
            #expect(chapter.text.hasPrefix(chapter.title))
            #expect(chapter.styleRuns == [.init(range: 0..<chapter.title.utf16.count, kind: .heading(level: level + 1))])
            #expect(chapter.attachments.isEmpty)
            #expect(!chapter.isFrontMatter)
        }
        // A heading indented with full-width spaces is trimmed like any paragraph.
        #expect(try book.chapter(at: 5).text == "第三章 雨夜\n雨下了一整夜。")
        // A volume heading directly followed by a chapter heading is a chapter of its own.
        #expect(try book.chapter(at: 6).text == "第二卷 山水有相逢")
    }

    @Test func textBeforeTheFirstHeadingIsTheFrontChapter() throws {
        let front = try book.chapter(at: 0)
        #expect(front.title == TXTBook.frontChapterTitle)
        #expect(front.text == "《山海行》\n作者：青衫客\n内容简介：少年自小镇而出，行走山海之间。")
        #expect(front.styleRuns.isEmpty)
        #expect(front.isFrontMatter)
        #expect(book.chapterInfo(at: 0) == .init(hasHeading: false, part: 1, partCount: 1, level: 0, utf16Length: front.text.utf16.count))
    }

    @Test func metadataComesFromFileNameAndAuthorLine() {
        #expect(book.metadata.title == "山海行")
        #expect(book.metadata.author == "青衫客")
    }

    @Test func everyChapterIsNormalizedAndNothingIsLost() throws {
        for chapter in try book.allChapters() {
            #expect(TextNormalizer.isNormalized(chapter.text))
            #expect(!chapter.text.isEmpty)
        }
        #expect(try book.fullText().isIdentical(to: TextNormalizer.normalize(novel)))
    }

    @Test func outOfRangeAccessThrows() {
        #expect(throws: BookImportError.chapterOutOfRange(-1)) { try book.chapter(at: -1) }
        #expect(throws: BookImportError.chapterOutOfRange(book.chapterCount)) { try book.chapter(at: book.chapterCount) }
        #expect(book.chapterInfo(at: book.chapterCount) == nil)
        #expect(throws: BookImportError.resourceNotFound("cover.jpg")) { try book.resource(named: "cover.jpg") }
    }

    @Test func staticPreviewMatchesTheOpenedBook() {
        #expect(TXTBook.previewTOC(text: novel, rules: ChapterRule.defaults) == book.toc)
        #expect(book.previewTOC(rules: ChapterRule.defaults) == book.toc)
    }
}

@Suite struct DefaultRuleTests {
    @Test(arguments: [
        "第一章", "第一章 风起", "第一章风起", "第12章 夜雨", "第１２章 夜雨", "第一千二百三十四章 大结局",
        "第两百章 归途", "第〇章", "第二十回 夜探", "第三节 课后", "第5集 重逢", "第九话 约定", "第二篇 江湖",
        "第十章：真相", "第十章 你是谁？", "正文 第一章 开始", "第一卷", "第一卷 风起", "第二部 归来", "卷三 北上",
        "第一卷 风起 第一章 少年", "第一節 開始", "第三話 約定", "第一萬零一章 終",
        "序章", "序章 缘起", "序", "序言", "楔子", "引子", "前言", "后记", "後記", "尾声", "终章", "終章 落幕",
        "番外", "番外篇", "番外三 上元", "番外：少年游",
        "Chapter 1", "CHAPTER 12", "chapter 3: The Road", "Chapter IV", "Chapter Twenty-One", "Chapter 1.",
        "Chapter 7 - Home", "Prologue", "EPILOGUE", "Epilogue: Ten Years Later", "Part 2", "Book One", "Volume 3: Dawn",
    ])
    func recognizes(_ line: String) {
        #expect(isHeading(line))
        // Leading and trailing spaces, ASCII or full-width, do not matter.
        #expect(isHeading("　　\(line)　"))
        #expect(isHeading("  \(line)\t"))
    }

    @Test(arguments: [
        "他翻到第一章，开始读。", "故事要从第一章 说起", "“第一章 风起”", "第一章的内容很精彩，他这样想。",
        "第二天，他们出发了。", "第一次见面的时候", "第三者", "第章", "章节目录", "第一百二十三四五六七八章",
        "前言不搭后语", "序幕拉开的时候天已经黑了", "他写了一篇后记", "卷起袖子就干", "卷一百次也没用",
        "Chapter 1 was the hardest to write.", "The chapter 2 draft", "Chapters 1-3", "Part of the plan",
        "Prologues are boring.", "Booking 3 rooms", "Chapter did not end",
    ])
    func ignores(_ line: String) {
        #expect(!isHeading(line))
    }

    @Test func longLinesAreNeverHeadings() {
        let justFits = "第一章 " + String(repeating: "长", count: 56)
        #expect(justFits.utf16.count == 60)
        #expect(isHeading(justFits))
        #expect(!isHeading(justFits + "长"))

        let toc = TXTBook.previewTOC(text: "前文\n\(justFits)\n后文", rules: ChapterRule.defaults, options: .init(maxTitleLength: 20))
        #expect(titles(toc) == [""])
    }

    @Test func defaultRulesAreValidUniqueAndEnabled() {
        #expect(ChapterRule.defaults.allSatisfy { $0.isValid && $0.isEnabled })
        #expect(Set(ChapterRule.defaults.map(\.id)).count == ChapterRule.defaults.count)
        #expect(ChapterRule.defaults.filter { $0.kind == .volume }.map(\.id) == ["zh.volume", "en.volume"])
    }
}

@Suite struct CustomRuleTests {
    private let text = """
    开场白。
    § 1 起
    第一段。
    第一章 承
    第二段。
    § 2 转
    第三段。
    """

    @Test func patternsWithBackReferencesAndInlineFlagsWorkNextToOtherRules() {
        // Group numbers and flags must keep their meaning when several rules are active.
        let framed = ChapterRule(id: "custom.framed", name: "Framed", pattern: #"^(=+) .+ \1$"#)
        let caseless = ChapterRule(id: "custom.scene", name: "Scene", pattern: "(?i)^scene \\d+$")
        let sample = "== 开端 ==\n正文。\n=== 不对称 ==\nSCENE 2\n正文。\n第一章 承\n正文。\nChapter 9\n正文。"
        let toc = TXTBook.previewTOC(text: sample, rules: ChapterRule.defaults + [framed, caseless])
        #expect(titles(toc) == ["== 开端 ==", "SCENE 2", "第一章 承", "Chapter 9"])
        // The flag of one rule does not leak into the next: "chapter" is case-insensitive by
        // its own rule, the Roman numeral after it is not.
        #expect(titles(TXTBook.previewTOC(text: "chapter iv\n正文。", rules: [caseless] + ChapterRule.defaults)) == [""])
    }

    @Test func customListReplacesTheDefaults() {
        let rule = ChapterRule(id: "custom.section", name: "Section sign", pattern: "^§ ?\\d+")
        #expect(titles(TXTBook.previewTOC(text: text, rules: [rule])) == ["", "§ 1 起", "§ 2 转"])
        #expect(titles(TXTBook.previewTOC(text: text, rules: ChapterRule.defaults)) == ["", "第一章 承"])
        #expect(titles(TXTBook.previewTOC(text: text, rules: ChapterRule.defaults + [rule])) == ["", "§ 1 起", "第一章 承", "§ 2 转"])
    }

    @Test func disabledAndInvalidRulesAreIgnored() {
        var disabled = ChapterRule(id: "custom.section", name: "Section sign", pattern: "^§ ?\\d+")
        disabled.isEnabled = false
        let broken = ChapterRule(id: "custom.broken", name: "Broken", pattern: "^(第[")
        #expect(!broken.isValid)
        #expect(titles(TXTBook.previewTOC(text: text, rules: [disabled, broken])) == [""])
        #expect(titles(TXTBook.previewTOC(text: text, rules: [])) == [""])
    }

    @Test func firstMatchingRuleDecidesTheKind() {
        let asVolume = ChapterRule(id: "custom.section", name: "Section sign", pattern: "^§ ?\\d+", kind: .volume)
        let toc = TXTBook.previewTOC(text: text, rules: [asVolume] + ChapterRule.defaults)
        #expect(toc.map(\.level) == [0, 0, 1, 0])
    }

    @Test func openingWithCustomRulesMatchesThePreview() throws {
        let directory = try TemporaryDirectory()
        let rules = [ChapterRule(id: "custom.section", name: "Section sign", pattern: "^§ ?\\d+")]
        let url = try directory.write(text)
        let book = try TXTBook(url: url, options: .init(rules: rules))
        #expect(titles(book.toc) == ["", "§ 1 起", "§ 2 转"])
        #expect(try book.chapter(at: 1).text == "§ 1 起\n第一段。\n第一章 承\n第二段。")
        // Previewing other rules on an open book gives what reopening with them would.
        let reopened = try TXTBook(url: url)
        #expect(book.previewTOC(rules: ChapterRule.defaults) == reopened.toc)
    }

    @Test func rulesRoundTripThroughJSON() throws {
        let data = try JSONEncoder().encode(ChapterRule.defaults)
        #expect(try JSONDecoder().decode([ChapterRule].self, from: data) == ChapterRule.defaults)

        // Fields added later default sensibly, so hand-written or older lists still load.
        let minimal = Data(#"[{"id":"x","pattern":"^x$"}]"#.utf8)
        let decoded = try JSONDecoder().decode([ChapterRule].self, from: minimal)
        #expect(decoded == [ChapterRule(id: "x", name: "", pattern: "^x$", isEnabled: true, kind: .chapter)])
    }
}

@Suite struct TOCLevelTests {
    @Test func chaptersAloneAreFlat() {
        let toc = TXTBook.previewTOC(text: "第一章 甲\n正文。\n第二章 乙\n正文。\n后记\n正文。", rules: ChapterRule.defaults)
        #expect(titles(toc) == ["第一章 甲", "第二章 乙", "后记"])
        #expect(toc.map(\.level) == [0, 0, 0])
    }

    @Test func volumesAloneAreFlat() {
        let toc = TXTBook.previewTOC(text: "第一卷 甲\n正文。\n第二卷 乙\n正文。", rules: ChapterRule.defaults)
        #expect(toc.map(\.level) == [0, 0])
    }

    @Test func volumeAndChapterOnOneLineIsAChapter() {
        let text = "第一卷 风起 第一章 少年\n正文。\n第一卷 风起 第二章 远行\n正文。\n第二卷 云涌 第三章 归来\n正文。"
        let toc = TXTBook.previewTOC(text: text, rules: ChapterRule.defaults)
        #expect(toc.count == 3)
        #expect(toc.map(\.level) == [0, 0, 0])
    }

    @Test func englishPartsAndChapters() {
        let text = "Prologue\nText.\nPart One\nChapter 1\nText.\nChapter 2: Rain\nText.\nPart Two\nChapter 3\nText.\nEpilogue\nText."
        let toc = TXTBook.previewTOC(text: text, rules: ChapterRule.defaults)
        #expect(titles(toc) == ["Prologue", "Part One", "Chapter 1", "Chapter 2: Rain", "Part Two", "Chapter 3", "Epilogue"])
        #expect(toc.map(\.level) == [0, 0, 1, 1, 0, 1, 1])
    }

    @Test func aHeadingPrintedTwiceIsOneChapter() throws {
        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write("第一章 惊蛰\n第一章 惊蛰\n正文一。\n第二章 小镇\n\n第二章 小镇\n正文二。\n"))
        #expect(titles(book.toc) == ["第一章 惊蛰", "第二章 小镇"])
        #expect(try book.chapter(at: 0).text == "第一章 惊蛰\n第一章 惊蛰\n正文一。")
    }

    @Test func authorLineVariants() throws {
        let directory = try TemporaryDirectory()
        func author(_ head: String) throws -> String? {
            try TXTBook(url: directory.write(head + "\n第一章 开始\n正文。\n")).metadata.author
        }
        #expect(try author("作者：青衫客") == "青衫客")
        #expect(try author("作者:青衫客") == "青衫客")
        #expect(try author("　　作者 ： 青衫客　") == "青衫客")
        #expect(try author("书名：山海行 作者：青衫客 类别：武侠") == "青衫客")
        #expect(try author("《山海行》\n\nAuthor: Jane Q. Writer") == "Jane Q. Writer")
        #expect(try author("《山海行》") == nil)
        #expect(try author("这位作者很神秘。") == nil)
    }

    @Test func titleOptionOverridesTheFileName() throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write("正文。\n", named: "下载 (3).final.txt")
        #expect(try TXTBook(url: url).metadata.title == "下载 (3).final")
        #expect(try TXTBook(url: url, options: .init(title: "山海行")).metadata.title == "山海行")
    }
}
