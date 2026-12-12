import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

@Suite struct MarkdownBookTests {
    private func open(_ markdown: String, named name: String = "book.md") throws -> MarkdownBook {
        let directory = try TemporaryDirectory()
        return try MarkdownBook(url: directory.write(markdown, named: name))
    }

    private func open(data: Data, named name: String = "book.md") throws -> MarkdownBook {
        let directory = try TemporaryDirectory()
        return try MarkdownBook(url: directory.write(data, named: name))
    }

    // MARK: Blocks

    @Test func everyBlockKind() throws {
        let markdown = """
            # Notes

            Intro with *emphasis*, **strong**, ~~struck~~, `code` and a [link](https://example.com),
            on two lines.\\
            After a hard break.

            > Quoted line one
            > still quoted.
            >
            > Second quoted paragraph.

            ```swift
            let x = 1
              indented()
            ```

            1. first
            2. second
               - nested bullet
            3. third

            * apple
            * pear

            ---

            | Name | Age |
            |------|-----|
            | Ann  | 30  |

            <div>Block <b>HTML</b> &amp; text</div>

            Text with <span>inline</span> tags.
            """
        let book = try open(markdown)
        #expect(book.chapterCount == 1)
        let chapter = try book.chapter(at: 0)
        #expect(chapter.text == """
            Notes
            Intro with emphasis, strong, struck, code and a link, on two lines.
            After a hard break.
            Quoted line one still quoted.
            Second quoted paragraph.
            let x = 1
            indented()
            1. first
            2. second
            • nested bullet
            3. third
            • apple
            • pear
            ⸻
            Name | Age
            Ann | 30
            Block HTML & text
            Text with inline tags.
            """)
        #expect(chapter.texts(of: .heading(level: 1)) == ["Notes"])
        #expect(chapter.texts(of: .emphasis) == ["emphasis"])
        #expect(chapter.texts(of: .strong) == ["strong", "Name | Age"])
        #expect(chapter.texts(of: .strikethrough) == ["struck"])
        #expect(chapter.texts(of: .block(.quote, accent: nil)) == ["Quoted line one still quoted.\nSecond quoted paragraph."])
        #expect(chapter.texts(of: .block(.box, accent: nil)) == ["let x = 1\nindented()"])
        #expect(chapter.texts(of: .noIndent) == ["let x = 1\nindented()", "⸻"])
        #expect(chapter.texts(of: .alignment(.center)) == ["⸻"])
        #expect(book.metadata.title == "Notes")
        try checkInvariants(book)
    }

    @Test func chaptersAtTheTopMostHeadingLevelThatRepeats() throws {
        let markdown = """
            # The Long Road

            A novel.

            ## Departure

            Text one.

            ### A scene

            More.

            ## The River

            Text two.
            """
        let book = try open(markdown)
        #expect(book.chapterCount == 3)
        #expect(book.toc.map(\.title) == ["", "Departure", "A scene", "The River"])
        #expect(book.toc.map(\.chapterIndex) == [0, 1, 1, 2])
        #expect(book.toc.map(\.level) == [0, 0, 1, 0])
        let departure = try book.chapter(at: 1)
        #expect(departure.text == "Departure\nText one.\nA scene\nMore.")
        #expect(departure.texts(of: .heading(level: 3)) == ["A scene"])
        #expect(book.toc[2].utf16Offset == departure.text.utf16Range(of: "A scene")?.lowerBound)
        #expect(book.metadata.title == "The Long Road")
    }

    @Test func chineseTextAndEncodings() throws {
        let markdown = "# 山海行\n\n## 第一章 风起\n\n夜色深沉，少年站在山巅之上。\n\n## 第二章 远行\n\n第二天清晨，他背起行囊。\n"
        let expected = "山海行\n第一章 风起\n夜色深沉，少年站在山巅之上。\n第二章 远行\n第二天清晨，他背起行囊。"
        let utf8 = try open(markdown)
        #expect(try utf8.fullText() == expected)
        #expect(utf8.toc.map(\.title) == ["", "第一章 风起", "第二章 远行"])

        let gb18030 = try #require(markdown.data(using: TXTEncoding.gb18030))
        #expect(try open(data: gb18030).fullText() == expected)

        let utf16 = try #require(markdown.data(using: .utf16LittleEndian))
        #expect(try open(data: Data([0xFF, 0xFE]) + utf16).fullText() == expected)
        let utf16BE = try #require(markdown.data(using: .utf16BigEndian))
        #expect(try open(data: Data([0xFE, 0xFF]) + utf16BE).fullText() == expected)
        #expect(try open(data: Data([0xEF, 0xBB, 0xBF]) + Data(markdown.utf8)).fullText() == expected)
        // UTF-32's little-endian mark begins with UTF-16's: it is told apart first.
        let utf32 = try #require(markdown.data(using: .utf32LittleEndian))
        #expect(try open(data: Data([0xFF, 0xFE, 0x00, 0x00]) + utf32).fullText() == expected)
        let utf32BE = try #require(markdown.data(using: .utf32BigEndian))
        #expect(try open(data: Data([0x00, 0x00, 0xFE, 0xFF]) + utf32BE).fullText() == expected)
    }

    @Test func withoutHeadingsTheChapterRulesDecide() throws {
        let markdown = "第一章 风起\n\n夜色深沉。\n\n第二章 远行\n\n第二天清晨。\n"
        let book = try open(markdown)
        #expect(book.toc.map(\.title) == ["第一章 风起", "第二章 远行"])
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 1)) == ["第二章 远行"])
    }

    // MARK: Metadata

    @Test func frontMatterGivesTitleAndAuthor() throws {
        let markdown = """
            ---
            title: "The Long Road"
            author: Jane Doe
            tags:
              - travel
            ---

            # Chapter One

            Text.
            """
        let book = try open(markdown)
        #expect(book.metadata.title == "The Long Road")
        #expect(book.metadata.author == "Jane Doe")
        #expect(try book.fullText() == "Chapter One\nText.")
    }

    @Test func windowsAndOldMacLineEnds() throws {
        // "\r\n" is one Character in Swift: a search for "\n" never finds it.
        let markdown = "---\ntitle: \"The Long Road\"\nauthor: Jane Doe\n---\n\n# Chapter One\n\nText.\n\n# Chapter Two\n\nMore.\n"
        for lineEnd in ["\r\n", "\r"] {
            let book = try open(markdown.replacingOccurrences(of: "\n", with: lineEnd), named: "story.md")
            #expect(book.metadata.title == "The Long Road")
            #expect(book.metadata.author == "Jane Doe")
            #expect(book.toc.map(\.title) == ["Chapter One", "Chapter Two"])
            #expect(try book.fullText() == "Chapter One\nText.\nChapter Two\nMore.")
        }
        // Pieces are cut in a file with Windows line ends as in any other.
        var long = ""
        for index in 1...200 { long += "## Chapter \(index)\r\n\r\nSome text for chapter \(index).\r\n\r\n" }
        let pieces = try MarkdownSource(Data(long.utf8)).pieces(length: 300)
        #expect(pieces.count > 10)
        #expect(pieces.allSatisfy { $0.hasPrefix("## ") || $0.hasPrefix("Some text") })
    }

    @Test func chapterHeadingsDoNotNameTheBook() throws {
        let english = try open("# Chapter 1\n\nText one.\n\n# Chapter 2\n\nText two.\n", named: "my-novel.md")
        #expect(english.metadata.title == "my-novel")
        let chinese = try open("## 第一章 风起\n\n夜色深沉。\n\n## 第二章 远行\n\n第二天清晨。\n", named: "山海行.md")
        #expect(chinese.metadata.title == "山海行")
        // One chapter heading alone, which the chapter rules know for one, names no book either.
        #expect(try open("# Chapter 1\n\nThe only chapter.\n", named: "excerpt.md").metadata.title == "excerpt")
        // A heading above the chapters does.
        let titled = try open("# 山海行\n\n## 第一章 风起\n\n夜色深沉。\n\n## 第二章 远行\n\n第二天清晨。\n", named: "file.md")
        #expect(titled.metadata.title == "山海行")
    }

    @Test func aChapterNumberAndNameAsTwoHeadingsStartOneChapter() throws {
        var markdown = ""
        for (index, name) in ["Departure", "The River", "Home"].enumerated() {
            markdown += "## Chapter \(index + 1)\n\n## \(name)\n\nText of chapter \(index + 1).\n\n"
        }
        let book = try open(markdown)
        #expect(book.chapterCount == 3)
        #expect(book.toc.map(\.title) == ["Chapter 1 Departure", "Chapter 2 The River", "Chapter 3 Home"])
        let first = try book.chapter(at: 0)
        #expect(first.text == "Chapter 1\nDeparture\nText of chapter 1.")
        #expect(first.texts(of: .heading(level: 2)) == ["Chapter 1", "Departure"])
        try checkInvariants(book)
    }

    @Test func aRuleThatOpensTheTextIsNoFrontMatter() throws {
        let markdown = "---\n\nThe story begins.\n\n---\n\nIt goes on.\n"
        let book = try open(markdown, named: "story.markdown")
        #expect(try book.fullText() == "⸻\nThe story begins.\n⸻\nIt goes on.")
        #expect(book.metadata.title == "story")
    }

    // MARK: Images

    @Test func htmlReadsAsHTML() throws {
        // An HTML block's source line breaks are spaces; <br> and block tags break lines.
        let block = try open("Intro.\n\n<p>A long paragraph\nwrapped over\nthree lines.</p>\n\nAfter.\n")
        #expect(try block.fullText() == "Intro.\nA long paragraph wrapped over three lines.\nAfter.")
        let blocks = try open("<div>One<br/>two</div>\n<p>Three</p><p>Four</p>\n\nText.\n")
        #expect(try blocks.fullText() == "One\ntwo\nThree\nFour\nText.")
        // Inside <pre>, the lines stay lines.
        let pre = try open("<pre>\nline one\n  line two\n</pre>\n\nText.\n")
        #expect(try pre.fullText() == "line one\nline two\nText.")
        // Inline, <br> is a line break; other tags are dropped.
        let verse = try open("The rose is red,<br>\nThe violet blue.<br/>\nSugar is <span>sweet</span>.\n")
        #expect(try verse.fullText() == "The rose is red,\nThe violet blue.\nSugar is sweet.")
    }

    /// In an HTML block a "<" that starts no tag is text, and character references are read
    /// as a browser reads them.
    @Test func htmlBlockTextKeepsLessThanSignsAndReadsReferences() {
        #expect(MarkdownConverter.textOfHTML("<p>Price < 5 dollars today only</p>") == "\nPrice < 5 dollars today only\n")
        #expect(MarkdownConverter.textOfHTML("<p>if x < y and y > z then stop</p>") == "\nif x < y and y > z then stop\n")
        #expect(MarkdownConverter.textOfHTML("<div>Copyright &copy; 2020 &mdash; Jane&#8217;s &hellip; x &lt; y &#x41; &amp;lt; &bogus; & more</div>")
            == "\nCopyright © 2020 — Jane’s … x < y A &lt; &bogus; & more\n")
    }

    @Test func imagesInDataURIsAreKeptOthersDropped() throws {
        let markdown = "# Pictures\n\nA dot: ![A dot](\(Sample.pngDataURI)) and ![gone](images/pic.png) here.\n"
        let book = try open(markdown)
        let chapter = try book.chapter(at: 0)
        #expect(chapter.text == "Pictures\nA dot: \u{FFFC} and here.")
        #expect(chapter.attachments.map(\.resourceName) == ["image-1.png"])
        #expect(chapter.attachments.first?.altText == "A dot")
        #expect(try book.resource(named: "image-1.png") == Sample.png)
        try checkInvariants(book)
    }

    // MARK: Pieces

    @Test func piecesCutWhereANewBlockStarts() throws {
        var markdown = ""
        for index in 1...40 {
            markdown += "## Chapter \(index)\n\nSome *text* for chapter \(index).\n\n- item a\n- item b\n\n"
            markdown += "```\ncode line\n\n# not a heading\n```\n\n> quote\n> more\n\nA closing paragraph.\n\n"
        }
        let source = try MarkdownSource(Data(markdown.utf8))
        let pieces = source.pieces(length: 300)
        #expect(pieces.count > 10)
        #expect(pieces.joined() == markdown)
        // No piece starts inside a fence, a list or a quote.
        #expect(pieces.dropFirst().allSatisfy { $0.hasPrefix("## ") || $0.hasPrefix("A closing") || $0.hasPrefix("Some ") })

        #expect(try convert(pieces) == convert([markdown]))
    }

    /// Converted in pieces, the document is the same as converted at once.
    private func convert(_ pieces: [some StringProtocol]) throws -> RichDocument {
        var converter = MarkdownConverter(embedded: EmbeddedResources())
        for piece in pieces { try converter.add(piece) }
        return converter.finish()
    }

    @Test func piecesNeverCutInsideLiteralHTML() throws {
        var markdown = ""
        for index in 0..<30 { markdown += "Paragraph \(index) with some words in it.\n\n" }
        markdown += "<!--\nEditor's note\n\nSecret draft text\n\nMore of it\n-->\n\nAfter the comment.\n\n"
        for index in 30..<40 { markdown += "Paragraph \(index) with some words in it.\n\n" }
        markdown += "<pre>\nCode line\n\nAnother code line\n</pre>\n\nAfter the code.\n\n"
        for index in 40..<50 { markdown += "Paragraph \(index) with some words in it.\n\n" }
        markdown += "<?php\n\necho 'x';\n\n?>\n\nThe end.\n"
        let source = try MarkdownSource(Data(markdown.utf8))
        let pieces = source.pieces(length: 200)
        #expect(pieces.count > 5)
        #expect(pieces.joined() == markdown)
        #expect(!pieces.contains { $0.hasPrefix("Secret") || $0.hasPrefix("More of") || $0.hasPrefix("Another") || $0.hasPrefix("echo") })
        let whole = try convert([markdown])
        #expect(!whole.text.contains("Secret"))
        #expect(try convert(pieces) == whole)
    }

    @Test func referenceLinksReachAcrossPieces() throws {
        var markdown = "See [the map][1], [The Coast] and ![a dot][dot] here.\n\n"
        for index in 0..<30 { markdown += "Paragraph \(index) with some words in it.\n\n" }
        markdown += "[1]: https://example.com/map\n[the   coast]: <https://example.com/coast> \"The coast\"\n"
        markdown += "[dot]: \(Sample.pngDataURI)\n\n```\n[2]: https://example.com/not-a-definition\n```\n"
        let source = try MarkdownSource(Data(markdown.utf8))
        let inputs = source.parserInputs(length: 200)
        #expect(inputs.count > 5)
        let whole = try convert([markdown])
        #expect(whole.text.hasPrefix("See the map, The Coast and \u{FFFC} here."))
        #expect(try convert(inputs) == whole)
        // Without the definitions, the first piece shows its links as brackets.
        #expect(try convert(source.pieces(length: 200)).text.hasPrefix("See [the map][1]"))
        // Inside fenced code, a definition is text; it is given to no piece.
        #expect(!inputs.dropLast().contains { $0.contains("not-a-definition") })
    }

    @Test func aPieceWithoutAPlaceToCutIsCutAnyway() throws {
        let length = 1_000
        let limit = MarkdownSource.forcedCutFactor * length
        // One line with a run every two characters, and a file without blank lines.
        let dense = String(repeating: "*a ", count: 10_000)
        let oneLine = try MarkdownSource(Data(dense.utf8)).pieces(length: length)
        #expect(oneLine.count > 5)
        #expect(oneLine.allSatisfy { $0.utf8.count <= limit })
        #expect(oneLine.joined() == dense)
        let noBlankLines = (0..<2_000).map { "Line \($0) of a book that never leaves a blank line." }.joined(separator: "\n")
        let lines = try MarkdownSource(Data(noBlankLines.utf8)).pieces(length: length)
        #expect(lines.count > 10)
        #expect(lines.allSatisfy { $0.utf8.count <= limit + 100 })
        #expect(lines.joined() == noBlankLines)
        // Fenced code is one run of text: never cut, however long.
        let code = "Before.\n\n```\n" + String(repeating: "let x = 1\n", count: 2_000) + "```\n\nAfter.\n"
        let fenced = try MarkdownSource(Data(code.utf8)).pieces(length: length)
        #expect(fenced.filter { $0.contains("let x = 1") }.count == 1)
        #expect(fenced.contains { $0.contains("```\nlet x = 1") && $0.contains("let x = 1\n```\n") })
        #expect(fenced.joined() == code)
    }

    @Test func denseFormattingIsRefused() throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write(String(repeating: "*a* ", count: 300), named: "dense.md")
        #expect(throws: BookImportError.tooLong) {
            try MarkdownBook(url: url, chapterRules: ChapterRule.defaults, maxRuns: 100)
        }
        #expect(try MarkdownBook(url: url, chapterRules: ChapterRule.defaults, maxRuns: 300).chapterCount == 1)
        // A run carried on across soft breaks counts once.
        let wrapped = try directory.write("*" + Array(repeating: "an italic line", count: 200).joined(separator: "\n") + "*\n", named: "wrapped.md")
        #expect(try MarkdownBook(url: wrapped, chapterRules: ChapterRule.defaults, maxRuns: 1).chapter(at: 0).styleRuns.count == 1)
    }

    @Test func deepQuotesAreLimited() throws {
        let deep = String(repeating: ">", count: 20_000) + " start\n" + String(repeating: "> ", count: 40) + "spaced\n"
            + "- " + String(repeating: "> - ", count: 30) + "listed\n"
        let source = try MarkdownSource(Data(deep.utf8))
        let lines = source.text.split(separator: "\n")
        #expect(lines.map { $0.count { $0 == ">" } } == [16, 16, 16])
        #expect(lines[0] == String(repeating: ">", count: 16) + "start")
        #expect(lines[1] == String(repeating: "> ", count: 16) + "spaced")
        #expect(lines[2].hasSuffix("- - - - listed"))
        // Fenced code keeps its own.
        let code = "```\n" + String(repeating: ">", count: 40) + "\n```\n"
        #expect(try MarkdownSource(Data(code.utf8)).text == code)
        // Lazy lines after a deep quote: each would carry every level.
        let line = "The rain kept falling on the old stone bridge, and nobody in the village minded it.\n"
        let lazy = "# Chapter 0\n\n" + String(repeating: ">", count: 10_000) + " start\n" + String(repeating: line, count: 2_000)
        let book = try open(lazy)
        #expect(try book.fullText().contains("start The rain kept falling on the old stone bridge"))
    }

    /// The encoding the user picked decodes the file, as a TXT book's does; it is honored
    /// even when the text looks wrong, so the user can pick again.
    @Test func thePickedEncodingDecodesTheFile() throws {
        let markdown = "# Книга\n\n## Глава 1\n\nПривет, мир.\n"
        let directory = try TemporaryDirectory()
        let url = try directory.write(try #require(markdown.data(using: .windowsCP1251)), named: "book.md")
        let book = try MarkdownBook(url: url, encoding: .windowsCP1251)
        #expect(try book.fullText() == "Книга\nГлава 1\nПривет, мир.")
        let binary = try directory.write(Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 % 7) }), named: "binary.md")
        #expect(throws: BookImportError.encodingUndetermined) { try MarkdownBook(url: binary) }
    }

    @Test func refusals() throws {
        #expect(throws: BookImportError.noText) { try open("<!-- nothing -->\n\n   \n") }
        #expect(throws: BookImportError.encodingUndetermined) {
            try open(data: Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 % 7) }))
        }
        #expect(MarkdownBook.fileExtensions == ["md", "markdown"])
    }
}
