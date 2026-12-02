import CoreGraphics
import CoreModel
import Foundation
import Testing
@testable import PDFImport

/// Made-up English paragraphs, long enough to run over several lines and pages.
enum SampleText {
    static let english = [
        "The lighthouse keeper counted the ships every evening, writing their names in a ledger that nobody else had ever read. When the fog came in from the north, he lit the lamp an hour early and listened for the horns that told him where the fishing boats were.",
        "His daughter preferred the long walk to the village, where the baker saved her the burnt loaves and the postmaster told her which letters had come from the city. She carried them home in a canvas bag and read the addresses aloud to the gulls on the way.",
        "In the winter the road was closed for weeks at a time. They lived on dried fish, potatoes and the apples from the old orchard behind the station, and in the evenings they played cards by the stove while the wind tried every window in turn.",
        "Nobody remembered who had planted the orchard. Some said it was the first keeper, a sailor from the south who had grown tired of the sea; others said the trees were older than the tower itself and had belonged to a farm that the cliff had long since swallowed.",
        "When spring came the girl climbed to the gallery each morning to watch the boats leave the harbor. She knew them all by their sails: the patched red one, the white one with the black stripe, and the small blue one that always came back first.",
        "The inspector arrived in the last week of April with a new lens packed in straw and a list of questions about the oil. He stayed three days, ate everything that was put in front of him, and left a tin of peppermints on the kitchen table when he went.",
    ]

    static let chinese = [
        "灯塔看守人每天傍晚都会数一数经过的船只，把它们的名字写进一本从来没有别人读过的账簿里。北边起雾的时候，他会提早一个小时点灯，然后静静地听着渔船的号角声。",
        "他的女儿更喜欢走那条通往村子的长路。面包师总会给她留下烤焦的面包，邮局的人会告诉她哪些信是从城里寄来的。她用帆布包把信背回家，一路上把地址念给海鸥听。",
        "冬天的时候，道路常常一封就是好几个星期。他们靠鱼干、土豆和站后老果园里的苹果过日子，晚上就在炉子边打牌，听着风一扇窗一扇窗地试探。",
    ]
}

@Suite struct ParagraphTests {
    /// Three pages and more of justified, indented paragraphs with a running head and page
    /// numbers: the text comes back paragraph for paragraph, without either.
    @Test func justifiedIndentedParagraphsComeBackWhole() throws {
        let paragraphs = SampleText.english + SampleText.english + SampleText.english
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.set([.heading("Chapter One")] + paragraphs.map { .paragraph($0) })
        let data = writer.finish()
        #expect(writer.pageCount >= 3)
        try PDFFixtures.withBook(data) { book in
            #expect(book.chapterCount == 1)
            let chapter = try book.chapter(at: 0)
            #expect(chapter.text == (["Chapter One"] + paragraphs).joined(separator: "\n"))
            #expect(!chapter.text.contains("A TEST BOOK"))
            #expect(!chapter.text.contains("Made-Up Chapters"))
            #expect(chapter.styleRuns.contains(ChapterContent.StyleRun(range: 0..<11, kind: .heading(level: 1))))
            #expect(chapter.styleRuns.contains(ChapterContent.StyleRun(range: 0..<11, kind: .alignment(.center))))
            #expect(chapter.styleRuns.count == 2)
        }
    }

    /// Ragged-right paragraphs with no indent and a blank line between them.
    @Test func raggedBlockParagraphsSplitAtGaps() throws {
        let paragraphs = SampleText.english + SampleText.english
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        var blocks: [BookTypesetter.Block] = []
        for paragraph in paragraphs {
            blocks.append(.lines(PDFWriter.lines(of: paragraph, width: typesetter.measure), indent: false))
            blocks.append(.gap)
        }
        typesetter.set(blocks)
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try (0..<book.chapterCount).map { try book.chapter(at: $0).text }.joined(separator: "\n")
            #expect(text == paragraphs.joined(separator: "\n"))
        }
    }

    /// Paragraphs set in blocks over many pages, with page numbers: nothing but the numbers
    /// goes, though the first and last lines of page after page stand apart above or below
    /// a blank line in the same place.
    @Test func blockParagraphsOverManyPagesKeepEveryLine() throws {
        let sentences = SampleText.english.flatMap { paragraph in
            paragraph.split(separator: ".").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { $0 + "." }
        }
        var random = SeededGenerator(seed: 7)
        let paragraphs = (0..<160).map { index -> String in
            if Int.random(in: 0..<4, using: &random) == 0 {
                return "\"\(["Yes", "No", "The fog", "Wait"].randomElement(using: &random) ?? ""),\" she said (\(index))."
            }
            let count = Int.random(in: 1...3, using: &random)
            return (0..<count).map { _ in sentences.randomElement(using: &random) ?? "" }.joined(separator: " ") + " (\(index))"
        }
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set(paragraphs.flatMap { [.lines(PDFWriter.lines(of: $0, width: typesetter.measure), indent: false), .gap] })
        #expect(writer.pageCount >= 10)
        let pageCount = writer.pageCount
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try (0..<book.chapterCount).map { try book.chapter(at: $0).text }.joined(separator: "\n")
            let found = text.split(separator: "\n")
            // Every paragraph whole; one ending in a full line at the foot of a page may run
            // on into the next, as nothing on the page tells them apart.
            #expect(paragraphs.allSatisfy { text.contains($0) })
            #expect(found.count >= paragraphs.count - pageCount)
            #expect(!found.contains { Int($0) != nil })
        }
    }

    /// Numerals in the body's size that open sections at the top of pages are text, not page
    /// numbers.
    @Test func sectionNumeralsOpeningPagesStay() throws {
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        let numerals = ["I", "II", "III", "IV"]
        typesetter.set(numerals.enumerated().flatMap { index, numeral -> [BookTypesetter.Block] in
            (index > 0 ? [.pageBreak] : []) + [.line([Segment(text: numeral)], .centered)] + SampleText.english.prefix(2).map { .paragraph($0) }
        })
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try (0..<book.chapterCount).map { try book.chapter(at: $0).text }.joined(separator: "\n")
            let expected = numerals.flatMap { [$0] + SampleText.english.prefix(2) }
            #expect(text.split(separator: "\n").map(String.init) == expected)
        }
    }

    /// A footnote at the foot of a page comes after the paragraph it interrupts, which runs
    /// on over the page break whole.
    @Test func footnotesFollowTheParagraphTheyInterrupt() throws {
        let paragraph = (SampleText.english + SampleText.english.prefix(3)).joined(separator: " ")
        let note = "1 The ledger is kept in the tower to this day."
        let lines = PDFWriter.lines(of: paragraph, width: 320, firstIndent: 22)
        let writer = try PDFWriter()
        var index = 0
        for page in 0..<2 {
            writer.beginPage()
            var y: CGFloat = 540
            while index < lines.count, page == 1 || y >= 100 {
                let last = index == lines.count - 1
                writer.draw([Segment(text: lines[index])], x: index == 0 ? 72 : 50, y: y, justifiedWidth: last ? nil : (index == 0 ? 298 : 320))
                index += 1
                y -= 14
            }
            if page == 0 { writer.draw(note, x: 50, y: 70, size: 8) }
        }
        #expect(index == lines.count)
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try book.chapter(at: 0).text
            #expect(text == paragraph + "\n" + note)
        }
    }

    /// End-of-line hyphens: taken out where they split a word, kept in compounds and before
    /// a capital.
    @Test func hyphenationIsUndone() throws {
        let lines = [
            "It was a well-",
            "known fact that the hyphen-",
            "ation of words at the end of a line is a matter of some-",
            "thing like taste, said the Anglo-",
            "Saxon printer to his uncharacteristi-",
            "cally quiet apprentice, who was self-",
            "taught and liked to re-",
            "turn early.",
        ]
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set([.lines(lines, indent: true)])
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try book.chapter(at: 0).text
            #expect(text == "It was a well-known fact that the hyphenation of words at the end of a line is a matter of something like taste, said the Anglo-Saxon printer to his uncharacteristically quiet apprentice, who was self-taught and liked to return early.")
        }
    }

    /// A hyphen before a digit stays, with no space; Cyrillic words split at a line end
    /// join, and compounds the book writes whole within a line keep their hyphen.
    @Test func hyphensBeforeDigitsAndInOtherAlphabets() throws {
        let lines = [
            "In the mid-",
            "1990s the town grew, and in the year 1990-",
            "1995 it was rebuilt; the clerk wrote напи-",
            "сал in the ledger, and что-то else, and also что-",
            "то more, and then COVID-",
            "19 came.",
        ]
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set([.lines(lines, indent: true)])
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try book.chapter(at: 0).text
            #expect(text == "In the mid-1990s the town grew, and in the year 1990-1995 it was rebuilt; the clerk wrote написал in the ledger, and что-то else, and also что-то more, and then COVID-19 came.")
        }
    }

    /// Chinese paragraphs indented two full-width spaces: lines join with nothing between
    /// them, Latin words inside included.
    @Test func chineseParagraphsJoinWithoutSpaces() throws {
        let paragraphs = SampleText.chinese + [
            "她拿起手机，用iPhone拍下了海面上的日落，又打开Wi-Fi把照片发给远在城里的姑妈。姑妈回信说，城里已经很久没有见过这样干净的天空了，她想在夏天结束之前回来住几天。",
        ] + SampleText.chinese
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set(paragraphs.map { .chinese($0) })
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try (0..<book.chapterCount).map { try book.chapter(at: $0).text }.joined(separator: "\n")
            #expect(text == paragraphs.joined(separator: "\n"))
        }
    }

    /// Two columns: PDFKit reads the left column, then the right; a paragraph running from
    /// the foot of one into the head of the next stays one paragraph.
    @Test func twoColumnPagesReadColumnByColumn() throws {
        let paragraphs = Array(SampleText.english.prefix(4))
        let writer = try PDFWriter(width: 560, height: 400)
        var lines: [(String, Bool)] = []
        for paragraph in paragraphs {
            let broken = PDFWriter.lines(of: paragraph, width: 230, firstIndent: 16)
            lines += broken.enumerated().map { ($1, $0 == 0) }
        }
        writer.beginPage()
        let perColumn = (lines.count + 1) / 2
        for (index, (line, first)) in lines.enumerated() {
            let column = index < perColumn ? 0 : 1
            let row = index % perColumn
            let x: CGFloat = (column == 0 ? 40 : 300) + (first ? 16 : 0)
            let last = index + 1 == lines.count || lines[index + 1].1
            writer.draw([Segment(text: line)], x: x, y: 360 - CGFloat(row) * 14, justifiedWidth: last ? nil : 230 - (first ? 16 : 0))
        }
        try PDFFixtures.withBook(writer.finish()) { book in
            let text = try book.chapter(at: 0).text
            #expect(text == paragraphs.joined(separator: "\n"))
        }
    }
}
