import Foundation
import Testing
@testable import PDFImport

struct OCRTableTests {
    private let bounds = CGRect(x: 40, y: 330, width: 340, height: 145)
    private let cells = [430, 380, 330].map { y in
        [CGRect(x: 40, y: y, width: 75, height: 45), CGRect(x: 120, y: y, width: 260, height: 45)]
    }

    private var page: PDFPageText {
        var page = RuleTests.page([
            RuleTests.line("Introduction.", y: 500),
            RuleTests.line("Style", y: 450), RuleTests.line("Write for readers", x: 135, y: 450),
            RuleTests.line("管理人员需要更少", x: 135, y: 406, width: 110),
            RuleTests.line("风格", y: 398), RuleTests.line("的细节。", x: 135, y: 390),
            RuleTests.line("Channel", y: 350), RuleTests.line("Consider the audience", x: 135, y: 350),
            RuleTests.line("Afterwards.", y: 300)
        ])
        page.recognized = true
        return page
    }

    @Test func keepsWordsAndReadsEachRowOnce() throws {
        #expect(OCRTable.candidate(page.lines, width: page.width))
        let result = OCRTable.reflow(page, bounds: bounds, cells: cells)
        #expect(try RuleTests.paragraphs([result]) == [
            "Introduction.", "Style: Write for readers", "风格：管理人员需要更少的细节。",
            "Channel: Consider the audience", "Afterwards."
        ])
        let saved = try JSONEncoder().encode(result)
        #expect(try JSONDecoder().decode(PDFPageText.self, from: saved) == result)
    }

    @Test func ambiguousOrMissingCellsKeepTheOriginalPage() {
        var overlapping = cells
        overlapping[0][1] = bounds
        #expect(OCRTable.reflow(page, bounds: bounds, cells: overlapping) == page)
        #expect(OCRTable.reflow(page, bounds: bounds, cells: Array(cells.dropFirst())) == page)
        var empty = cells
        empty[1][1] = .zero
        #expect(OCRTable.reflow(page, bounds: bounds, cells: empty) == page)
    }

    @Test func ordinaryProseSkipsDocumentRecognition() {
        #expect(!OCRTable.candidate(RuleTests.filler(24, from: 500), width: 400))
    }
}
