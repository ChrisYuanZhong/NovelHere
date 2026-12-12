import CoreModel
import EPUBImport
import Foundation
import Testing
@testable import RichTextImport

/// Where the owner's test EPUB is on this machine. The book is copyrighted and is never part
/// of the repository, and neither is its location: the path comes from the environment
/// variable `NOVELHERE_TEST_EPUB`, or else from the key "testEPUB" in the gitignored file
/// `TestFixtures/paths.local.json` at the repository root (`NOVELHERE_PATHS_FILE` names
/// another such file). Without one, the tests that need the book are skipped.
enum LocalTestBook {
    static let path: String? = {
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["NOVELHERE_TEST_EPUB"], !value.isEmpty {
            return NSString(string: value).expandingTildeInPath
        }
        // <repository>/NovelHereCore/Tests/<target>/<this file>
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = environment["NOVELHERE_PATHS_FILE"].map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }
            ?? repository.appendingPathComponent("TestFixtures/paths.local.json")
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["testEPUB"] as? String, !value.isEmpty
        else { return nil }
        return NSString(string: value).expandingTildeInPath
    }()

    static var isAvailable: Bool {
        path.map { FileManager.default.isReadableFile(atPath: $0) } ?? false
    }

    static var url: URL { URL(fileURLWithPath: path ?? "") }
}

/// The owner's test novel, written out at run time as one RTF, one HTML and one Markdown file
/// (into a temporary directory, removed afterwards; nothing of it is kept), then imported:
/// every chapter must come back, under its title, with its text. Timings are printed.
@Suite struct RealBookTests {
    static var isAvailable: Bool { LocalTestBook.isAvailable }

    /// The book's chapters with a title, as (title, paragraphs after the heading).
    private static func chapters() throws -> [(title: String, paragraphs: [String])] {
        let book = try EPUBBook(url: LocalTestBook.url)
        var chapters: [(String, [String])] = []
        for index in 0..<book.chapterCount {
            let chapter = try book.chapter(at: index)
            guard !chapter.isFrontMatter, !chapter.title.isEmpty else { continue }
            var paragraphs = chapter.text.replacingOccurrences(of: "\u{FFFC}", with: "")
                .split(separator: "\n").map { TextNormalizer.normalizeLine(String($0)) }.filter { !$0.isEmpty }
            if paragraphs.first == chapter.title { paragraphs.removeFirst() }
            guard !paragraphs.isEmpty else { continue }
            chapters.append((chapter.title, paragraphs))
        }
        return chapters
    }

    private func check(_ book: some BookSource, against chapters: [(title: String, paragraphs: [String])]) throws {
        let titled = book.toc.filter { !$0.title.isEmpty && $0.level == 0 }
        #expect(titled.map(\.title) == chapters.map(\.title))
        let expected = chapters.map { ([$0.title] + $0.paragraphs).joined(separator: "\n") }.joined(separator: "\n")
        #expect(try book.fullText() == expected)
        try checkInvariants(book)
    }

    @Test(.enabled(if: RealBookTests.isAvailable))
    func theNovelAsRTFHTMLAndMarkdown() throws {
        let chapters = try Self.chapters()
        try #require(chapters.count > 100)
        let directory = try TemporaryDirectory()

        var rtf = ""
        var html = "<!DOCTYPE html>\n<html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><title>Test</title></head><body>\n"
        var markdown = ""
        for chapter in chapters {
            rtf += #"\pard\qc\plain\f1\b\fs32 "# + RTF.unicode(chapter.title) + #"\par"# + "\n"
            html += "<h2>\(escaped(chapter.title))</h2>\n"
            markdown += "## \(markdownEscaped(chapter.title))\n\n"
            for paragraph in chapter.paragraphs {
                rtf += #"\pard\fi480\plain\f1\fs24 "# + RTF.unicode(paragraph) + #"\par"# + "\n"
                html += "<p>\(escaped(paragraph))</p>\n"
                markdown += markdownEscaped(paragraph) + "\n\n"
            }
        }
        rtf = RTF.document(rtf, codePage: 936)
        html += "</body></html>\n"

        let rtfURL = try directory.write(rtf, named: "novel.rtf")
        let htmlURL = try directory.write(html, named: "novel.html")
        let markdownURL = try directory.write(markdown, named: "novel.md")
        try check(try measure("RTF", bytes: rtf.utf8.count) { try RTFBook(url: rtfURL) }, against: chapters)
        try check(try measure("HTML", bytes: html.utf8.count) { try HTMLBook(url: htmlURL) }, against: chapters)
        try check(try measure("Markdown", bytes: markdown.utf8.count) { try MarkdownBook(url: markdownURL) }, against: chapters)
    }

    private func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Text with Markdown's punctuation escaped, so it stays text.
    private func markdownEscaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\`*_{}[]()#+-.!|<>~".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }
}
