import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

/// Whole novels, generated: chapters and timings at the sizes real books have. The largest
/// run only when `NOVELHERE_LARGE_TESTS` is set (they take a while in a debug build); the
/// timings are printed.
@Suite struct LargeInputTests {
    static let runsLargeTests = ProcessInfo.processInfo.environment["NOVELHERE_LARGE_TESTS"] != nil

    /// A GBK RTF novel of about `megabytes` MB: bold, larger chapter headings and indented
    /// paragraphs with a few formatted words.
    static func rtfNovel(megabytes: Int) -> String {
        var body = #"\pard\qc\plain\f1\fs44 "# + RTF.gbk("山海行") + #"\par"# + "\n"
        var chapter = 0
        while body.utf8.count < megabytes << 20 {
            chapter += 1
            body += #"\pard\qc\plain\f1\b\fs32 "# + RTF.gbk("第\(chapter)章 远方") + #"\par"# + "\n"
            for (index, paragraph) in Sample.paragraphs(totalLength: 8_000, seed: UInt64(chapter)).enumerated() {
                let text = RTF.gbk(paragraph)
                body += index % 7 == 3
                    ? #"\pard\fi480\plain\f1\fs24 {\b "# + text + #"} {\cf2 "# + RTF.gbk("红字") + #"}\par"# + "\n"
                    : #"\pard\fi480\plain\f1\fs24 "# + text + #"\par"# + "\n"
            }
        }
        return RTF.document(body, codePage: 936)
    }

    @Test func rtfNovel() throws {
        let rtf = Self.rtfNovel(megabytes: 2)
        let directory = try TemporaryDirectory()
        let url = try directory.write(rtf, named: "novel.rtf")
        let book = try measure("RTF", bytes: rtf.utf8.count) { try RTFBook(url: url) }
        let titles = book.toc.map(\.title)
        #expect(titles.first == "")
        #expect(titles.dropFirst().allSatisfy { $0.hasPrefix("第") && $0.hasSuffix("章 远方") })
        #expect(book.chapterCount == book.toc.count)
        let chapter = try book.chapter(at: 1)
        #expect(chapter.texts(of: .heading(level: 2)) == ["第1章 远方"])
        #expect(chapter.texts(of: .color(ReaderColor(hex: 0xFF0000))).allSatisfy { $0 == "红字" })
        #expect(!chapter.texts(of: .strong).isEmpty)
        try checkInvariants(book)
    }

    @Test(.enabled(if: LargeInputTests.runsLargeTests))
    func twentyMegabyteRTF() throws {
        let rtf = Self.rtfNovel(megabytes: 20)
        let directory = try TemporaryDirectory()
        let url = try directory.write(rtf, named: "novel.rtf")
        let book = try measure("RTF", bytes: rtf.utf8.count) { try RTFBook(url: url) }
        #expect(book.chapterCount > 500)
    }

    @Test(.enabled(if: LargeInputTests.runsLargeTests))
    func largeHTMLAndMarkdown() throws {
        let paragraphs = Sample.paragraphs(totalLength: 3_000_000, seed: 5)
        var html = "<!DOCTYPE html><html><head><title>Novel</title></head><body><h1>Novel</h1>\n"
        var markdown = "# Novel\n\n"
        for (index, paragraph) in paragraphs.enumerated() {
            if index % 60 == 0 {
                html += "<h2>Chapter \(index / 60 + 1)</h2>\n"
                markdown += "## Chapter \(index / 60 + 1)\n\n"
            }
            html += "<p>\(paragraph) <em>Emphasis</em>.</p>\n"
            markdown += "\(paragraph) *Emphasis*.\n\n"
        }
        html += "</body></html>"
        let directory = try TemporaryDirectory()
        let htmlURL = try directory.write(html, named: "novel.html")
        let markdownURL = try directory.write(markdown, named: "novel.md")
        let htmlBook = try measure("HTML", bytes: html.utf8.count) { try HTMLBook(url: htmlURL) }
        let markdownBook = try measure("Markdown", bytes: markdown.utf8.count) { try MarkdownBook(url: markdownURL) }
        #expect(htmlBook.chapterCount == markdownBook.chapterCount)
        #expect(try htmlBook.fullText() == markdownBook.fullText())
    }
}
