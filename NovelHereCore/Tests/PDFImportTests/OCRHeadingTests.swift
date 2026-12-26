import Foundation
import CoreModel
import Testing
@testable import PDFImport

@Suite struct OCRHeadingTests {
    private func analyze(_ lines: [PDFTextLine]) throws -> PDFContents {
        var page = RuleTests.page(lines)
        page.recognized = true
        return try PDFAnalysis.analyze(pages: [page], outline: [])
    }

    @Test func multilingualHeadingsFromRecognizedLines() throws {
        let rows = ["Intro.", "Chapter the First", "The sea.", "Chapitre II", "La mer.", "제3장", "바다."]
        let contents = try analyze(rows.enumerated().map {
            RuleTests.line($0.element, y: 500 - Double($0.offset) * 12, width: 300)
        })
        #expect(contents.chapters.map(\.title) == ["", rows[1], rows[3], rows[5]])
    }

    @Test func fullWidthRowsBreakBeforeAndAfterTitles() throws {
        let rows = ["前文到此为止。", "第一话", "山下的村庄", "还在沉睡。", "第 一 百 零 二 回 归来", "归来时已入冬。", "第貳話", "雨又落了下来。"]
        let contents = try analyze(rows.enumerated().map {
            RuleTests.line($0.element, y: 500 - Double($0.offset) * 12, width: RuleTests.full)
        })
        #expect(contents.chapters.map(\.title) == ["", rows[1], rows[4], rows[6]])
        #expect(try contents.chapter(at: 1).text == "第一话\n山下的村庄还在沉睡。")
        #expect(try contents.chapter(at: 1).styleRuns == [.init(range: 0..<3, kind: .heading(level: 1))])
    }

    @Test func matchesAllPiecesOfOneRowTogether() throws {
        let contents = try analyze([
            RuleTests.line("前文。", y: 500, width: 300),
            RuleTests.line("第", y: 488, width: 20),
            RuleTests.line("一回", x: 75, y: 488, width: 30),
            RuleTests.line("归来", x: 130, y: 488, width: 220),
            RuleTests.line("正文。", y: 476, width: 300),
            RuleTests.line("第三回", y: 464, width: 30),
            RuleTests.line("合开始了", x: 90, y: 464, width: 260),
            RuleTests.line("第二話不說就走了", y: 452, width: 300),
            RuleTests.line("第一節課結束了", y: 440, width: 300),
        ])
        #expect(contents.chapters.map(\.title) == ["", "第一回归来"])
        #expect(try contents.chapter(at: 1).text == "第一回归来\n正文。第三回合开始了第二話不說就走了第一節課結束了")
    }

    @Test func chapterReferencesWithinPrintedRowsStayInTheBody() throws {
        let contents = try analyze([
            RuleTests.line("Chapter 1", y: 500, width: 110),
            RuleTests.line("She began reading", y: 480, width: 115),
            RuleTests.line("Chapter 3", x: 175, y: 480, width: 60),
            RuleTests.line("before falling asleep.", x: 240, y: 480, width: 120),
            RuleTests.line("Chapter 4 was her favorite.", y: 464, width: 300),
            RuleTests.line("他翻到了第三章。", y: 448, width: 300),
        ])
        #expect(contents.chapters.map(\.title) == ["Chapter 1"])
        let text = try contents.chapter(at: 0).text
        #expect(text.contains("Chapter 3 before falling asleep."))
        #expect(text.contains("他翻到了第三章。"))
    }

    @Test func embeddedByDefaultAndPrintedSectionsOnRequest() throws {
        var pages = ["第3章 数据治理", "第4章 数据架构"].enumerated().map { index, title in
            RuleTests.page([RuleTests.line(title, y: 460, width: 150),
                            RuleTests.line("3.1 引言", y: 400, width: 90),
                            RuleTests.line("引言正文。", y: 375, width: 300),
                            RuleTests.line("3.1.1", y: 340, width: 40),
                            RuleTests.line("业务驱动因素", x: 100, y: 340, width: 120),
                            RuleTests.line("3.14 是一个近似值。", y: 310, width: 300),
                            RuleTests.line("3.2：", y: 280, width: 40),
                            RuleTests.line("活动", x: 88.5, y: 280, width: 50),
                            RuleTests.line("本章正文。", y: 250, width: 300)], index: index)
        }
        for i in pages.indices { pages[i].recognized = true }
        let outline = [OutlineEntry(title: "3，数据治理", depth: 0, page: 0),
                       OutlineEntry(title: "4，数据架构", depth: 0, page: 1)]
        let book = try PDFAnalysis.analyze(pages: pages, outline: outline)
        #expect(book.usesBookmarks)
        #expect(book.toc.map(\.title) == ["3，数据治理", "4，数据架构"])
        let automatic = try book.chapters.indices.flatMap { i in
            PDFBook.detectedEntries(in: try book.chapter(at: i).text, chapterIndex: i)
        }
        #expect(automatic.map(\.level) == [0, 1, 2, 1, 0])
        #expect(automatic.map(\.title) == ["第3章 数据治理", "3.1 引言", "3.1.1业务驱动因素", "3.2：活动", "第4章 数据架构"])
        for entry in automatic {
            let chapter = try book.chapter(at: entry.chapterIndex)
            #expect((chapter.text as NSString).substring(from: entry.utf16Offset).hasPrefix(entry.title))
        }
        let duplicate = [outline[0], OutlineEntry(title: "Alias", depth: 0, page: 0)]
        let fallback = try PDFAnalysis.analyze(pages: pages, outline: duplicate)
        #expect(!fallback.usesBookmarks)
        #expect(fallback.toc.map(\.title) == automatic.map(\.title))
    }

    @Test func automaticOffsetsIncludeTextBeforeTheHeading() throws {
        let text = "Intro 📖\nChapter 2\n2.1 Notes\nEnd."
        let entries = PDFBook.detectedEntries(in: text, chapterIndex: 7)
        #expect(entries.map(\.chapterIndex) == [7, 7])
        #expect(entries.map(\.utf16Offset) == ["Intro 📖\n".utf16.count, "Intro 📖\nChapter 2\n".utf16.count])
    }

    @Test func alternatingMarginsWithBodyOutsideTheBand() throws {
        let pages = (0..<8).map { i in
            var page = RuleTests.page([
                RuleTests.line(i.isMultiple(of: 2) ? "数据管理指南" : (i == 1 ? "第3章数据治理" : "第3章 数据治理"), y: 530),
                RuleTests.line("第\(i)段正文。", y: 497),
                RuleTests.line("正文接着写。", y: 482),
                RuleTests.line("书籍名称", y: 28)
            ], index: i)
            page.recognized = true
            return page
        }
        let drops = PageFurniture.furniture(in: pages, bodySize: 10)
        #expect(drops.allSatisfy { $0 == [0, 3] })
    }

    @Test func noisyAlternatingRunningHeadsDoNotEraseNumberedHeadings() {
        let labels = ["The History of Music", "Chapter 1 Origins", "The Hist0ry of Music",
                      "Chapter 2 Origins", "The Histary of Music", "Chapter 3 Origins", "The History of Music"]
        let pages = labels.enumerated().map { i, title in
            var page = RuleTests.page([RuleTests.line(title, y: 536),
                                      RuleTests.line("Some body text.", y: 460),
                                      RuleTests.line("More text.", y: 445)], index: i)
            page.recognized = true
            return page
        }
        let drops = PageFurniture.furniture(in: pages, bodySize: 10)
        #expect(drops.map { $0.contains(0) } == [true, false, false, false, true, false, true])
    }

    @Test func geometryAffectsWrappingOnly() throws {
        let contents = try analyze(RuleTests.filler(8, from: 580) + [
            RuleTests.line("Chapter 1", x: 150, y: 480, width: 100),
            RuleTests.line("Another line.", x: 230, y: 464, width: 120),
            RuleTests.line("One line", x: 80, y: 452, width: 240),
            RuleTests.line("and the next.", x: 80, y: 440, width: 240),
        ])
        #expect(try contents.chapter(at: 1).text == "Chapter 1\nAnother line.\nOne line and the next.")
        #expect(try contents.chapter(at: 1).styleRuns == [.init(range: 0..<9, kind: .heading(level: 1))])
    }
}

extension OCRHeadingTests {
    @Test func printedContentsWithMissingLeadersAndPageNumbers() throws {
        let prefix = "目录\n第1章数据管理•\n1.1引言\n1.2概念2\n1.3框架15\n第2章数据伦理28\n第3章数据治理43\n3.1引言43\n"
        let body = "第1章 数据管理\n1.1 引言\n正文。\n第2章 数据伦理\n正文。\n第3章 数据治理\n3.1 引言\n正文。"
        let entries = PDFBook.detectedEntries(in: prefix + body, chapterIndex: 1)
        #expect(entries.map(\.title) == ["目录", "第1章 数据管理", "1.1 引言", "第2章 数据伦理", "第3章 数据治理", "3.1 引言"])
        #expect(entries.dropFirst().first?.utf16Offset == prefix.utf16.count)
        #expect(PDFBook.detectedEntries(in: prefix, chapterIndex: 0).map(\.title) == ["目录"])
    }

    @Test func contentsWithoutLabelAndShortRealChapters() {
        let text = "Chapter 1 Dawn ... 4\nChapter 2 Dusk ... 9\nChapter 3 Night ... 12\nChapter 1\nMorning.\nChapter 2\nEvening.\nChapter 3\nMidnight."
        #expect(PDFBook.detectedEntries(in: text, chapterIndex: 0).map(\.title) == ["Contents", "Chapter 1", "Chapter 2", "Chapter 3"])
    }
}

extension OCRHeadingTests {
    @Test func contentsCaptionIsPreservedAcrossWritingSystems() {
        let lists = [
            ("目 錄", "第一章 開始 ⋯ １\n第二章 歸來 ⋯ １４"),
            ("目次", "はじめに　１\n終わりに　２６"),
            ("목차", "여는 글 3\n닫는 글 17"),
            ("TABLE DES MATIÈRES", "Préface iv\nPremière partie ix"),
            ("Inhaltsverzeichnis", "Einleitung 3\nSchluss 23"),
            ("Índice general", "Introducción 2\nConclusión 32"),
            ("Оглавление", "Предисловие 2\nГлава первая 7"),
            ("المحتويات", "مقدمة ٣\nخاتمة ٤٩"),
            ("جدول المحتويات", "٣ ـــــ مقدمة\n٤٩ ـــــ خاتمة"),
            ("תוכן העניינים", "הקדמה 4\nסיום 44"),
            ("विषय सूची", "परिचय २\nअंत ४३"),
            ("İÇİNDEKİLER", "Önsöz 1\nSonuç 9")
        ]
        for (caption, list) in lists {
            let front = "Title 📘\n"
            let prefix = front + caption + "\n" + list + "\n"
            let entries = PDFBook.detectedEntries(in: prefix + "Chapter 1\nHere is the story.", chapterIndex: 2)
            #expect(entries.map(\.title) == [caption, "Chapter 1"])
            #expect(entries.first?.utf16Offset == front.utf16.count)
            #expect(entries.last?.utf16Offset == prefix.utf16.count)
        }
    }

    @Test func plainHeadingsAreNotPageReferences() {
        let text = "Contents\nChapter 10\nDaybreak.\nChapter 11\nNightfall.\nChapter 12\nThe end."
        #expect(PDFBook.detectedEntries(in: text, chapterIndex: 0).map(\.title) == ["Chapter 10", "Chapter 11", "Chapter 12"])
    }
}

extension OCRHeadingTests {
    @Test func repeatedCaptionsAndWrappedRowsRemainOneChapter() {
        let wrapped = String(repeating: "long row ", count: 15)
        let list = "目录\n第1章 春天1\n第2章 夏天21\n目录\n第3章 秋天41\n第4章 冬天61\n" + wrapped + "\n致谢83\n附录：84"
        let entries = PDFBook.detectedEntries(in: list + "\n第1章 春天\n正文。", chapterIndex: 0)
        #expect(entries.map(\.title) == ["目录", "第1章 春天"])
    }
}
