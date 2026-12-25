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
