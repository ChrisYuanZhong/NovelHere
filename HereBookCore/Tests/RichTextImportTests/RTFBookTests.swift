import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

@Suite struct RTFBookTests {
    private func open(_ rtf: String, named name: String = "book.rtf") throws -> RTFBook {
        let directory = try TemporaryDirectory()
        return try RTFBook(url: directory.write(rtf, named: name))
    }

    // MARK: Text

    @Test func readsGBKBytesInCodePage936() throws {
        // In a font that names no character set (\f0) or the default one: the document's code page.
        for fonts in [#"{\fonttbl{\f0\fswiss Helvetica;}}"#, #"{\fonttbl{\f0\fnil\fcharset1 SimSun;}}"#] {
            let rtf = RTF.document(
                #"\pard\f0\fs24 "# + RTF.gbk("第一章 风起云涌") + #"\par "# + RTF.gbk("夜色深沉，少年站在山巅之上。") + #"\par"#,
                codePage: 936, fonts: fonts)
            #expect(try open(rtf).fullText() == "第一章 风起云涌\n夜色深沉，少年站在山巅之上。")
        }
        // In a font with its own character set (GB2312), and with no font selected.
        let bySet = RTF.document(#"\pard\f1\fs24 "# + RTF.gbk("第一章 风起云涌") + #"\par"#, codePage: 936)
        #expect(try open(bySet).fullText() == "第一章 风起云涌")
        let noFont = RTF.document(#"\pard\fs24 "# + RTF.gbk("第一章 风起云涌") + #"\par"#, codePage: 936)
        #expect(try open(noFont).fullText() == "第一章 风起云涌")
    }

    @Test func readsOtherCodePagesInFontsWithoutACharacterSet() throws {
        func escaped(_ text: String, _ encoding: String.Encoding) throws -> String {
            try #require(text.data(using: encoding)).map { $0 < 0x80 ? String(UnicodeScalar($0)) : #"\'"# + String($0, radix: 16) }.joined()
        }
        let fonts = #"{\fonttbl{\f0\fswiss Helvetica;}}"#
        let cases: [(Int, String, String.Encoding)] = [
            (950, "第一章 風起", TextEncodings.big5), (932, "吾輩は猫である", .shiftJIS), (1251, "Глава первая", .windowsCP1251),
        ]
        for (codePage, text, encoding) in cases {
            let rtf = RTF.document(#"\pard\f0 "# + (try escaped(text, encoding)) + #"\par"#, codePage: codePage, fonts: fonts)
            #expect(try open(rtf).fullText() == text)
        }
    }

    @Test func readsGBKBytesByTheFontCharacterSet() throws {
        // As WordPad writes Chinese: code page 1252 for the document, GB2312 (charset 134) for the font.
        let fonts = #"{\fonttbl{\f0\fswiss\fcharset0 Arial;}{\f1\fnil\fcharset134 \'cb\'ce\'cc\'e5;}}"#
        let rtf = RTF.document(#"\pard\f1\fs24 "# + RTF.gbk("你好，世界") + #"\f0  Hello\par"#, codePage: 1252, fonts: fonts)
        #expect(try open(rtf).fullText() == "你好，世界 Hello")
    }

    @Test func readsUnicodeEscapes() throws {
        // \uN with its fallback character, negative N for units above 0x7FFF, a surrogate pair,
        // \uc0 (no fallback), and \'e9 in the ANSI code page.
        let rtf = RTF.document(
            #"\pard\uc1 "# + RTF.u(31532) + RTF.u(19968) + RTF.u(31456) + " " + RTF.u(-10179) + RTF.u(-8704)
                + #" caf\'e9\par {\uc0 "# + RTF.u(20320, fallback: "") + RTF.u(22909, fallback: "") + #"}\par"#)
        let book = try open(rtf)
        #expect(try book.fullText() == "第一章 😀 café\n你好")
    }

    @Test func paragraphsLineBreaksAndPageBreaks() throws {
        let rtf = RTF.document(#"\pard one\line two\par\par\par three\page four\par   \par"#)
        #expect(try open(rtf).fullText() == "one\ntwo\nthree\nfour")
    }

    @Test func aLineBreakDoesNotEndTheParagraph() throws {
        // A heading on two lines is one heading, so one chapter.
        var body = ""
        for (index, title) in ["Departure", "The River", "Home"].enumerated() {
            body += #"\pard\qc\plain\f0\fs32 Chapter \#(index + 1)\line \#(title)\par"# + "\n"
            for paragraph in Sample.paragraphs(totalLength: 600, seed: UInt64(index)) { body += RTF.body(paragraph) }
        }
        let book = try open(RTF.document(body))
        #expect(book.chapterCount == 3)
        #expect(book.toc.map(\.title) == ["Chapter 1 Departure", "Chapter 2 The River", "Chapter 3 Home"])
        let first = try book.chapter(at: 0)
        #expect(first.text.hasPrefix("Chapter 1\nDeparture\n"))
        #expect(first.texts(of: .alignment(.center)) == ["Chapter 1\nDeparture"])
        try checkInvariants(book)

        // A list item on two lines is one item: one marker, one number.
        let lists = #"{\*\listtable{\list\listtemplateid2{\listlevel\levelnfc0\levelstartat1{\leveltext\'02\'00.;}{\levelnumbers\'01;}}\listid2}}"#
            + #"{\*\listoverridetable{\listoverride\listid2\ls2}}"#
        let list = RTF.document(
            lists + RTF.body("Before.")
                + #"\pard\li720\fi-360\ls2 {\listtext\tab 1.\tab}first\line continued\par {\listtext\tab 2.\tab}second\par"# + "\n"
                + RTF.body("After."))
        #expect(try open(list).fullText() == "Before.\n1. first\ncontinued\n2. second\nAfter.")
    }

    // MARK: Formatting against the body

    @Test func keepsWhatDiffersFromTheBody() throws {
        let rtf = RTF.document(
            RTF.body("Plain body text that sets the style of the book.")
                + #"\pard\fi480\plain\f0\fs24\cf3 A {\b bold} and {\i slanted} word, {\cf2 red text}, {\fs36 large}, {\fs16 small}, "#
                + #"{\ul under}, {\strike struck}, x{\super 2} and H{\sub 2}O.\par"# + "\n"
                + RTF.body("More plain body text, so the body is what most of the text is."))
        let book = try open(rtf)
        let chapter = try book.chapter(at: 0)
        #expect(book.chapterCount == 1)
        #expect(chapter.texts(of: .strong) == ["bold"])
        #expect(chapter.texts(of: .emphasis) == ["slanted"])
        #expect(chapter.texts(of: .color(ReaderColor(hex: 0xFF0000))) == ["red text"])
        #expect(chapter.texts(of: .textScale(1.5)) == ["large"])
        #expect(chapter.texts(of: .textScale(0.75)) == ["small"])
        #expect(chapter.texts(of: .underline) == ["under"])
        #expect(chapter.texts(of: .strikethrough) == ["struck"])
        #expect(chapter.texts(of: .superscript) == ["2"])
        #expect(chapter.texts(of: .subscript) == ["2"])
        // The body's dark gray, size and indent are the reader's to set: no runs for them.
        #expect(!chapter.styleRuns.contains { $0.kind == .color(ReaderColor(hex: 0x333333)) })
        #expect(!chapter.styleRuns.contains { $0.kind == .noIndent })
    }

    @Test func aDocumentInOneStyleHasNoRuns() throws {
        let body = (1...5).map { _ in #"\pard\fi360\plain\f0\fs22\cf3 Every paragraph is set the same way, in dark gray.\par"# }
        let chapter = try open(RTF.document(body.joined(separator: "\n"))).chapter(at: 0)
        #expect(chapter.styleRuns.isEmpty)
    }

    @Test func boldBodyMarksNoStrong() throws {
        let body = (1...4).map { _ in #"\pard\plain\b\fs24 All of the book is bold.\par"# }.joined(separator: "\n")
            + #"\pard\plain\b\fs24 Then a {\b0 light} word.\par"#
        let chapter = try open(RTF.document(body)).chapter(at: 0)
        #expect(chapter.texts(of: .strong).isEmpty)
    }

    @Test func paragraphAlignmentIndentsAndQuotes() throws {
        let rtf = RTF.document(
            RTF.body("An indented body paragraph, as most of them are in this book.")
                + RTF.body("Another indented body paragraph, longer than the odd ones below.")
                + #"\pard\qc\plain\f0\fs24\cf3 Centered line\par"# + "\n"
                + #"\pard\qr\fi480\plain\f0\fs24\cf3 Signed, the author\par"# + "\n"
                + #"\pard\plain\f0\fs24\cf3 Set flush.\par"# + "\n"
                + #"\pard\li1440\ri720\fi480\plain\f0\fs24\cf3 A quoted passage, set in.\par"# + "\n"
                + #"\pard\qj\fi480\plain\f0\fs24\cf3 Justified text follows the reader's setting.\par"# + "\n"
                + RTF.body("A third indented body paragraph, as before."))
        let chapter = try open(rtf).chapter(at: 0)
        #expect(chapter.texts(of: .alignment(.center)) == ["Centered line"])
        #expect(chapter.texts(of: .alignment(.trailing)) == ["Signed, the author"])
        #expect(chapter.texts(of: .noIndent) == ["Centered line", "Set flush."])
        #expect(chapter.texts(of: .block(.quote, accent: nil)) == ["A quoted passage, set in."])
        #expect(!chapter.styleRuns.contains { $0.kind == .alignment(.justified) || $0.kind == .alignment(.leading) })
    }

    @Test func listItemsGetTheirMarkers() throws {
        let lists = #"{\*\listtable{\list\listtemplateid1{\listlevel\levelnfc23{\leveltext\'01"# + RTF.u(8226) + #";}{\levelnumbers;}}\listid1}"#
            + #"{\list\listtemplateid2{\listlevel\levelnfc0\levelstartat1{\leveltext\'02\'00.;}{\levelnumbers\'01;}}\listid2}}"#
            + #"{\*\listoverridetable{\listoverride\listid1\ls1}{\listoverride\listid2\ls2}}"#
        let rtf = RTF.document(
            lists + RTF.body("Before the lists.")
                + #"\pard\li720\fi-360\ls1 {\listtext\tab "# + RTF.u(8226) + #"\tab}apples\par {\listtext\tab "# + RTF.u(8226) + #"\tab}pears\par"# + "\n"
                + #"\pard\li720\fi-360\ls2 {\listtext\tab 1.\tab}first\par {\listtext\tab 2.\tab}second\par"# + "\n"
                + RTF.body("After the lists."))
        let chapter = try open(rtf).chapter(at: 0)
        #expect(chapter.text == "Before the lists.\n• apples\n• pears\n1. first\n2. second\nAfter the lists.")
        // Indented as lists are, they are no quotation.
        #expect(!chapter.styleRuns.contains { $0.kind == .block(.quote, accent: nil) })
    }

    // MARK: Chapters

    @Test func headingsBySizeStartChapters() throws {
        var body = #"\pard\qc\plain\f0\fs48 The Long Road\par"# + "\n" + RTF.body("A novel in three chapters.")
        for (index, title) in ["Departure", "The River", "Home"].enumerated() {
            body += #"\pard\qc\plain\f0\b\fs32 Chapter \#(index + 1): \#(title)\par"# + "\n"
            for paragraph in Sample.paragraphs(totalLength: 600, seed: UInt64(index)) { body += RTF.body(paragraph) }
        }
        let book = try open(RTF.document(body))
        #expect(book.chapterCount == 4)
        #expect(book.toc.map(\.title) == ["", "Chapter 1: Departure", "Chapter 2: The River", "Chapter 3: Home"])
        #expect(book.toc.map(\.chapterIndex) == [0, 1, 2, 3])
        let front = try book.chapter(at: 0)
        #expect(front.text == "The Long Road\nA novel in three chapters.")
        #expect(front.isFrontMatter)
        #expect(front.texts(of: .heading(level: 1)) == ["The Long Road"])
        let first = try book.chapter(at: 1)
        #expect(first.title == "Chapter 1: Departure")
        #expect(first.texts(of: .heading(level: 2)) == ["Chapter 1: Departure"])
        #expect(first.texts(of: .alignment(.center)) == ["Chapter 1: Departure"])
        // Headings keep the reader's sizes and weight: no size or strong runs in them.
        #expect(!first.styleRuns.contains { if case .textScale = $0.kind { true } else { false } })
        #expect(first.texts(of: .strong).isEmpty)
        try checkInvariants(book)
    }

    @Test func aChapterNumberAndNameAsTwoHeadingsStartOneChapter() throws {
        var body = ""
        for (index, title) in ["Departure", "The River", "Home"].enumerated() {
            body += #"\pard\qc\plain\f0\fs32 Chapter \#(index + 1)\par"# + "\n"
            body += #"\pard\qc\plain\f0\fs32 \#(title)\par"# + "\n"
            for paragraph in Sample.paragraphs(totalLength: 600, seed: UInt64(index)) { body += RTF.body(paragraph) }
        }
        let book = try open(RTF.document(body))
        #expect(book.chapterCount == 3)
        #expect(book.toc.map(\.title) == ["Chapter 1 Departure", "Chapter 2 The River", "Chapter 3 Home"])
        let first = try book.chapter(at: 0)
        #expect(first.texts(of: .heading(level: 1)) == ["Chapter 1", "Departure"])
        try checkInvariants(book)
    }

    @Test func boldParagraphsMatchingTheChapterRulesAreHeadings() throws {
        var body = ""
        for (index, title) in ["第一章 风起", "第二章 远行", "第三章 归来"].enumerated() {
            body += #"\pard\plain\f1\b\fs24 "# + RTF.gbk(title) + #"\par"# + "\n"
            for paragraph in Sample.paragraphs(totalLength: 300, seed: UInt64(index)) {
                body += #"\pard\fi480\plain\f1\fs24 "# + RTF.gbk(paragraph) + #"\par"# + "\n"
            }
        }
        let book = try open(RTF.document(body, codePage: 936))
        #expect(book.toc.map(\.title) == ["第一章 风起", "第二章 远行", "第三章 归来"])
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 1)) == ["第二章 远行"])
    }

    @Test func plainParagraphsFallBackToTheChapterRules() throws {
        var body = RTF.body("Title page text.")
        for index in 1...3 {
            body += RTF.body("Chapter \(index)")
            for paragraph in Sample.paragraphs(totalLength: 300, seed: UInt64(index)) { body += RTF.body(paragraph) }
        }
        let book = try open(RTF.document(body))
        #expect(book.toc.map(\.title) == ["", "Chapter 1", "Chapter 2", "Chapter 3"])
        #expect(try book.chapter(at: 2).texts(of: .heading(level: 1)) == ["Chapter 2"])
        #expect(try book.chapter(at: 0).isFrontMatter)
    }

    @Test func longTextWithoutHeadingsIsCutIntoParts() throws {
        let body = Sample.paragraphs(totalLength: 30_000, seed: 7).map(RTF.body).joined()
        let book = try open(RTF.document(body))
        let chapters = try book.allChapters()
        #expect(chapters.count >= 4)
        #expect(chapters.allSatisfy { $0.text.utf16.count <= 6_000 + 400 })
        #expect(book.toc.count == chapters.count)
        #expect(book.toc.allSatisfy { $0.title.isEmpty })
        #expect(TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc) == [false] + Array(repeating: true, count: chapters.count - 1))
        try checkInvariants(book)
    }

    // MARK: Metadata

    @Test func titleAndAuthorFromTheInfoGroup() throws {
        let rtf = RTF.document(RTF.body("Text."), info: #"{\info{\title The Long Road}{\author Jane Doe}}"#)
        let book = try open(rtf, named: "file-name.rtf")
        #expect(book.metadata.title == "The Long Road")
        #expect(book.metadata.author == "Jane Doe")
    }

    @Test func titleFromTheFileName() throws {
        let book = try open(RTF.document(RTF.body("Text.")), named: "My Story.rtf")
        #expect(book.metadata.title == "My Story")
        #expect(book.metadata.author == nil)
    }

    // MARK: Damaged and foreign input

    @Test func aFileCutShortKeepsItsText() throws {
        let rtf = RTF.document(RTF.body("First paragraph.") + #"{\b Second paragraph, cut"#)
        let cut = String(rtf.dropLast(2))
        #expect(try open(cut).fullText() == "First paragraph.\nSecond paragraph, cut")
    }

    /// A cut inside a control symbol does not swallow the braces that close the file.
    @Test(arguments: [#"\"#, #"\'"#, #"\'c"#])
    func aFileCutInsideAControlSymbolKeepsItsText(tail: String) throws {
        let rtf = #"{\rtf1\ansi\ansicpg1252{\fonttbl{\f0 Helvetica;}}\f0 First paragraph.\par {\b Second, cut"# + tail
        #expect(try open(rtf).fullText() == "First paragraph.\nSecond, cut")
        func cut(_ text: String) -> Int? {
            Data(text.utf8).withUnsafeBytes { RTFInput.incompleteControlAtEnd(in: $0.bindMemory(to: UInt8.self)) }
        }
        #expect(cut(#"{\rtf1 a\\"#) == nil)
        #expect(cut(#"{\rtf1 a\'e9"#) == nil)
        #expect(cut(#"{\rtf1 a\par"#) == nil)
    }

    @Test func leadingByteOrderMarkAndWhitespace() throws {
        let directory = try TemporaryDirectory()
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("\r\n  ".utf8) + Data(RTF.document(RTF.body("Hello.")).utf8)
        #expect(try RTFBook(url: directory.write(data, named: "bom.rtf")).fullText() == "Hello.")
    }

    @Test func longTextAndDenseFormattingAreRefused() throws {
        let directory = try TemporaryDirectory()
        let plain = try directory.write(RTF.document(RTF.body(String(repeating: "Long text. ", count: 200))), named: "long.rtf")
        #expect(throws: BookImportError.malformed("longer than 1000 characters")) {
            try RTFBook(url: plain, chapterRules: ChapterRule.defaults, maxCharacters: 1_000, maxRuns: .max)
        }
        #expect(try RTFBook(url: plain, chapterRules: ChapterRule.defaults, maxCharacters: 3_000, maxRuns: .max).chapterCount == 1)
        let dense = try directory.write(RTF.document(String(repeating: #"{\b a}{\i a}\par"#, count: 100)), named: "dense.rtf")
        #expect(throws: BookImportError.malformed("more than 50 runs of formatting")) {
            try RTFBook(url: dense, chapterRules: ChapterRule.defaults, maxCharacters: .max, maxRuns: 50)
        }
        #expect(try RTFBook(url: dense, chapterRules: ChapterRule.defaults, maxCharacters: .max, maxRuns: 1_000).chapterCount == 1)
        #expect(RTFBook.maxCharacters >= 8 << 20 && RTFBook.maxRuns >= 1 << 20)
    }

    @Test func groupsNestedTooDeeplyAreRefused() throws {
        func nested(_ depth: Int) -> String {
            #"{\rtf1 "# + String(repeating: "{", count: depth) + "deep" + String(repeating: "}", count: depth) + "}"
        }
        #expect(try open(nested(RTFInput.maxDepth - 1)).fullText() == "deep")
        #expect(throws: BookImportError.malformed("groups nested more than \(RTFInput.maxDepth) deep")) {
            try open(nested(RTFInput.maxDepth))
        }
        // Cut off that deep, too: refused before the reader is given it.
        #expect(throws: BookImportError.malformed("groups nested more than \(RTFInput.maxDepth) deep")) {
            try open(#"{\rtf1 "# + String(repeating: #"{\b "#, count: 50_000) + "x")
        }
    }

    @Test func refusals() throws {
        #expect(throws: BookImportError.unsupportedFormat) { try open("Just some text, no RTF here.") }
        #expect(throws: BookImportError.noText) { try open(#"{\rtf1\ansi {\fonttbl{\f0 Helvetica;}}\par\par }"#) }
        #expect(throws: BookImportError.unreadable) {
            try RTFBook(url: FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID()).rtf"))
        }
        let book = try open(RTF.document(RTF.body("Text.")))
        #expect(throws: BookImportError.chapterOutOfRange(1)) { try book.chapter(at: 1) }
        #expect(throws: BookImportError.resourceNotFound("x.png")) { try book.resource(named: "x.png") }
    }

    @Test func sniffing() {
        #expect(RTFBook.matches(head: Data(#"{\rtf1\ansi"#.utf8)))
        #expect(RTFBook.matches(head: Data([0xEF, 0xBB, 0xBF]) + Data("\n {\\rtf1".utf8)))
        #expect(!RTFBook.matches(head: Data(#"{\rt"#.utf8)))
        #expect(!RTFBook.matches(head: Data(#"Text {\rtf1"#.utf8)))
        #expect(!RTFBook.matches(head: Data("<html>".utf8)))
        #expect(!RTFBook.matches(head: Data()))
    }

    @Test func boldSurvivesAFontWithoutABoldFace() throws {
        // STSong has no bold or italic face on the Mac; the reader would drop \b and \i with it.
        let fonts = #"{\fonttbl{\f0\fnil\fcharset134 STSong;}{\f1\fnil\fcharset134 \'cb\'ce\'cc\'e5{\*\falt SimSun};}}"#
        let body = RTF.body("Body text to set the style, long enough to be the body.")
            + #"\pard\fi480\plain\f0\fs24\cf3 "# + RTF.gbk("这是") + #"{\b "# + RTF.gbk("加粗") + #"}"# + RTF.gbk("和") + #"{\i "#
            + RTF.gbk("倾斜") + #"}\f1 {\b "# + RTF.gbk("宋体") + #"}\par"#
        let chapter = try open(RTF.document(body, codePage: 936, fonts: fonts)).chapter(at: 0)
        #expect(chapter.texts(of: .strong) == ["加粗", "宋体"])
        #expect(chapter.texts(of: .emphasis) == ["倾斜"])
    }

    @Test func theFontTableKeepsNumbersAndCharacterSets() {
        let table = #"{\rtf1{\fonttbl{\f0\fnil\fcharset134 \'cb\'ce\'cc\'e5;}{\f1\fswiss\fcharset0\fprq2{\*\panose 020b0604020202020204}Arial{\*\falt Helv};}"#
            + #"\f2\froman Times New Roman;{\f3\fnil\fcharset2 Symbol;}}\f0 text}"#
        let rewritten = String(decoding: RTFFontTable.neutralized(Data(table.utf8)), as: UTF8.self)
        #expect(rewritten == #"{\rtf1{\fonttbl{\f0\fnil\fcharset134 Helvetica;}{\f1\fswiss\fcharset0\fprq2 Helvetica;}"#
            + #"{\f2\froman Helvetica;}{\f3\fnil\fcharset2 Symbol;}}\f0 text}"#)
        // A font without a character set (or with the default one) gets the document's code page.
        let declared = #"{\rtf1\ansi\ansicpg936{\fonttbl{\f0\fswiss Arial;}{\f1\fnil\fcharset1 SimSun;}{\f2\fnil\fcharset134 SimHei;}"#
            + #"{\f3\fnil\cpg950 MingLiU;}{\f4\froman\fcharset0 Times;}}\f0 text}"#
        #expect(String(decoding: RTFFontTable.neutralized(Data(declared.utf8)), as: UTF8.self)
            == #"{\rtf1\ansi\ansicpg936{\fonttbl{\f0\fswiss\cpg936 Helvetica;}{\f1\fnil\fcharset1\cpg936 Helvetica;}"#
            + #"{\f2\fnil\fcharset134 Helvetica;}{\f3\fnil\cpg950 Helvetica;}{\f4\froman\fcharset0 Helvetica;}}\f0 text}"#)
        // Windows-1252 is what the reader takes anyway.
        let western = Data(#"{\rtf1\ansi\ansicpg1252{\fonttbl{\f0\fswiss Arial;}}\f0 text}"#.utf8)
        #expect(String(decoding: RTFFontTable.neutralized(western), as: UTF8.self) == #"{\rtf1\ansi\ansicpg1252{\fonttbl{\f0\fswiss Helvetica;}}\f0 text}"#)
        // No table, or one that never closes: unchanged.
        let open = Data(#"{\rtf1{\fonttbl{\f0 Arial;}"#.utf8)
        #expect(RTFFontTable.neutralized(open) == open)
        let none = Data(#"{\rtf1 text}"#.utf8)
        #expect(RTFFontTable.neutralized(none) == none)
    }

    @Test func missingBracesAreCountedAsRTFWritesThem() {
        func depth(_ text: String) -> Int {
            Data(text.utf8).withUnsafeBytes { RTFInput.openGroups(in: $0.bindMemory(to: UInt8.self)) }
        }
        #expect(depth(#"{\rtf1 a}"#) == 0)
        #expect(depth(#"{\rtf1 {\b a}"#) == 1)
        #expect(depth(#"{\rtf1 \{ \} \\ {"#) == 2)
        #expect(depth(#"{\rtf1 {\bin3 }}}}"#) == 1)
        #expect(depth(#"{\rtf1 \'7b"#) == 1)
        #expect(depth(#"{\rtf1 \"#) == 1)
        // The count stops past the limit.
        let deep = Data((#"{\rtf1 "# + String(repeating: "{", count: 100) + String(repeating: "}", count: 101)).utf8)
        #expect(deep.withUnsafeBytes { RTFInput.openGroups(in: $0.bindMemory(to: UInt8.self), limit: 50) } == 51)
        #expect(deep.withUnsafeBytes { RTFInput.openGroups(in: $0.bindMemory(to: UInt8.self)) } == 0)
    }
}
