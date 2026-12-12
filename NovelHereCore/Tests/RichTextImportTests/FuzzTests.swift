import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

/// Seeded random damage to valid documents: every importer must throw or return a book that
/// keeps the model's promises, never trap and never hang.
@Suite struct FuzzTests {
    /// Damaged copies per format; `NOVELHERE_FUZZ_ITERATIONS` asks for more in a longer run.
    private static let iterations = ProcessInfo.processInfo.environment["NOVELHERE_FUZZ_ITERATIONS"].flatMap { Int($0) } ?? 400
    /// `NOVELHERE_FUZZ_SEED` varies the damage in a longer run.
    private static let seed = ProcessInfo.processInfo.environment["NOVELHERE_FUZZ_SEED"].flatMap { UInt64($0) } ?? 0

    private static let rtfTokens = [
        "{", "}", "\\", "\\'", "\\'b5", "\\u", "\\u-1?", "\\u99999999?", "\\bin", "\\bin99999 ", "\\par", "\\pict", "\\*",
        "\\fs-20", "\\fs999999", "\\cf99", "\\f99", "\\ls9", "\\li-99999", "\\qc", "\\super", "\\up999", "\\uc9", "\\'zz", "0",
    ]
    private static let htmlTokens = [
        "<", ">", "</", "<h1>", "</h1>", "<h2>", "<p>", "&", "&#xFFFFFF;", "&amp", "<!--", "-->", "<![CDATA[", "\"", "'",
        "<img src=\"data:image/png;base64,AAAA\">", "<br>", "<style>", "<script>", "<?xml", "<!DOCTYPE", "\u{0}", "\u{FFFC}",
    ]
    private static let markdownTokens = [
        "#", "##", "*", "**", "_", "`", "```", "~~~", ">", "|", "---", "-", "1.", "[", "]", "(", ")", "![", "\n", "\n\n",
        "<", "<div>", "\\", "&", "\u{FFFC}", "    ", "data:image/png;base64,", "\u{0}",
    ]

    /// One random edit: a flipped byte, an inserted token, a deleted or repeated stretch.
    private static func mutate(_ data: Data, tokens: [String], using rng: inout SplitMix64) -> Data {
        var bytes = [UInt8](data)
        let edits = Int.random(in: 1...8, using: &rng)
        for _ in 0..<edits {
            guard !bytes.isEmpty else {
                bytes = Array(tokens[Int.random(in: 0..<tokens.count, using: &rng)].utf8)
                continue
            }
            let position = Int.random(in: 0..<bytes.count, using: &rng)
            switch Int.random(in: 0..<5, using: &rng) {
            case 0:
                bytes[position] ^= UInt8.random(in: 1...255, using: &rng)
            case 1:
                bytes.insert(contentsOf: Array(tokens[Int.random(in: 0..<tokens.count, using: &rng)].utf8), at: position)
            case 2:
                let end = min(bytes.count, position + Int.random(in: 1...64, using: &rng))
                bytes.removeSubrange(position..<end)
            case 3:
                let end = min(bytes.count, position + Int.random(in: 1...64, using: &rng))
                let copy = Array(bytes[position..<end])
                for _ in 0..<Int.random(in: 1...20, using: &rng) { bytes.insert(contentsOf: copy, at: position) }
            default:
                bytes.insert(UInt8.random(in: 0...255, using: &rng), at: position)
            }
        }
        return Data(bytes)
    }

    /// Opens every input; a book that opens must keep the promises (`checkInvariants`).
    private func exercise<Book: BookSource>(
        _ inputs: [Data], named name: String, open: (URL) throws -> Book, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let directory = try TemporaryDirectory()
        let clock = ContinuousClock()
        var opened = 0
        let elapsed = try clock.measure {
            for (index, input) in inputs.enumerated() {
                let url = try directory.write(input, named: "\(index)-\(name)")
                guard let book = try? open(url) else { continue }
                opened += 1
                try checkInvariants(book, sourceLocation: sourceLocation)
            }
        }
        // Damage must not make a small file slow: no input may run away.
        #expect(elapsed < .seconds(60), sourceLocation: sourceLocation)
        #expect(opened > 0, sourceLocation: sourceLocation)
    }

    private static func inputs(from fixture: String, tokens: [String], seed: UInt64, count: Int) -> [Data] {
        var rng = SplitMix64(seed: seed)
        let data = Data(fixture.utf8)
        var inputs = (0..<count).map { _ in mutate(data, tokens: tokens, using: &rng) }
        // Every cut, at a step, from nothing to all but the last byte.
        inputs += stride(from: 0, to: data.count, by: max(1, data.count / 60)).map { data.prefix($0) }
        return inputs
    }

    // MARK: Fixtures

    static let rtfFixture: String = {
        let lists = #"{\*\listtable{\list\listtemplateid1{\listlevel\levelnfc0\levelstartat1{\leveltext\'02\'00.;}{\levelnumbers\'01;}}\listid1}}"#
            + #"{\*\listoverridetable{\listoverride\listid1\ls1}}"#
        return RTF.document(
            lists
                + #"\pard\qc\plain\f0\fs40 The Book\par"# + "\n"
                + #"\pard\plain\f1\b\fs24 "# + RTF.gbk("第一章 风起") + #"\par"# + "\n"
                + RTF.body("Body text with words in it, plain and simple.")
                + #"\pard\fi480\plain\f0\fs24\cf3 A {\b bold} {\i word} {\cf2 red} {\fs36 big} x{\super 2} {\ul u} {\strike s}\par"# + "\n"
                + #"\pard\li1440\plain\f0\fs24\cf3 A quote, set in.\par"# + "\n"
                + #"\pard\li720\fi-360\ls1 {\listtext 1.\tab}item\par"# + "\n"
                + #"{\field{\*\fldinst HYPERLINK "http://example.com"}{\fldrslt link}}\par"# + "\n"
                + #"\trowd\cellx2000\cellx4000 a\cell b\cell\row"# + "\n"
                + #"{\pict\pngblip\picw1\pich1 89504e470d0a1a0a}\par"# + "\n"
                + #"\pard\plain\f1\b\fs24 "# + RTF.gbk("第二章 远行") + #"\par"# + "\n"
                + RTF.body("More text, and " + RTF.u(31532) + " an escape."),
            codePage: 936, info: #"{\info{\title Fuzz}{\author Nobody}}"#)
    }()

    static let htmlFixture = """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><title>Fuzz</title><meta name="author" content="Nobody">
        <style>p { color: #333 } .x { font-size: 2em }</style></head>
        <body>
        <h1 id="top">The Book</h1>
        <h2 id="one">One</h2><p>Text with <em>emphasis</em>, <b>bold</b> and <span class="x">big</span> words.</p>
        <p><img src="\(Sample.pngDataURI)" alt="dot"/> and <a href="#two">a link</a>.</p>
        <blockquote><p>Quoted.</p></blockquote>
        <h2 id="two">Two</h2><p>第二章的文字。</p><ul><li>a</li><li>b</li></ul><table><tr><td>1</td><td>2</td></tr></table>
        </body></html>
        """

    static let markdownFixture = """
        ---
        title: Fuzz
        author: Nobody
        ---

        # The Book

        ## One

        Text with *emphasis*, **strong**, ~~struck~~ and `code`. ![dot](\(Sample.pngDataURI))

        > Quoted
        > text.

        1. first
        2. second
           - nested

        ```
        code
        ```

        | a | b |
        |---|---|
        | 1 | 2 |

        ## Two

        第二章的文字。<span>inline</span>

        <div>block</div>
        """

    // MARK: Tests

    /// Notes' syntax and the markers that carry them through the parsers (`NoteMarker`),
    /// as a file might forge them.
    private static let rtfNoteTokens = rtfTokens + [
        #"{\footnote "#, #"{\*\footnote "#, #"\chftn "#, #"\ftnalt "#, #"{\super\chftn}"#, "}}}", #"\u-7?"#, #"\u-6?"#,
        #"\u-5?"#, #"\u-8192?"#, #"\u-8191?"#, #"\u65529?"#, #"{\uc1\u-6?\u-8192?\u-5?}"#,
    ]
    private static let markdownNoteTokens = markdownTokens + [
        "[^1]", "[^a]", "[^", "]:", "[^1]: ", "\n[^b]: ", "\n    ", "\\[^1]", "`[^1]`", "\u{FFF9}", "\u{FFFA}", "\u{FFFB}",
        "\u{E000}", "\u{FFF9}\u{E001}\u{FFFB}",
    ]

    static let rtfNotesFixture: String = RTF.document(
        #"\pard\qc\plain\f0\fs40 Chapter 1"# + #"{\super\chftn{\footnote\pard\plain {\super\chftn} On the title.}}\par"# + "\n"
            + RTF.body("Body text with words in it.")
            + #"\pard\fi480\plain\f0\fs24\cf3 A note{\cs16\super \chftn {\footnote \pard\plain \s15\f0\fs20 {\cs16\super \chftn } "#
            + #"Its {\b bold} {\i text}.\par\pard\plain Second {\footnote inner} part.}} and an endnote"#
            + #"{\super\chftn}{\footnote\ftnalt\pard\plain \chftn  The end.} and a mark{\super *}{\footnote {\super *} Typed.}.\par"# + "\n"
            + #"\pard\qc\plain\f0\fs40 Chapter 2\par"# + "\n"
            + RTF.body("More text, and " + RTF.u(31532) + " an escape.")
            + #"\pard\plain Last{\super\chftn{\*\footnote \chftn Last note.}}\par"#)

    static let markdownNotesFixture = """
        # Chapter 1[^title]

        Text with a note[^a], code `[^a]`, an undefined [^x] and *emphasis[^b]*.

        - an item[^c]

        # Chapter 2

        Again[^a] and new[^d].

        [^title]: On the title.
        [^a]: The first note,
        lazily continued.

            With a second paragraph[^b].
        [^b]: **Bold** note.
        [^c]:
            Started on the next line.
        [^d]: ```
        [^unused]: Unused.
        """

    @Test func damagedRTFWithNotes() throws {
        let inputs = Self.inputs(from: Self.rtfNotesFixture, tokens: Self.rtfNoteTokens, seed: 0xF7F7 ^ Self.seed, count: Self.iterations)
        try exercise(inputs, named: "fuzz.rtf") { try RTFBook(url: $0) }
    }

    @Test func damagedMarkdownWithNotes() throws {
        let inputs = Self.inputs(
            from: Self.markdownNotesFixture, tokens: Self.markdownNoteTokens, seed: 0xD7D7 ^ Self.seed, count: Self.iterations)
        try exercise(inputs, named: "fuzz.md") { try MarkdownBook(url: $0) }
    }

    @Test func notesFixturesOpenWithTheirNotes() throws {
        let directory = try TemporaryDirectory()
        let rtf = try RTFBook(url: directory.write(Self.rtfNotesFixture, named: "notes.rtf"))
        #expect(try rtf.fullText().contains("———\n[1] On the title.\n[2] Its bold text.\nSecond part.\n[3] The end.\n[4] * Typed."))
        #expect(try rtf.fullText().hasSuffix("Last[5]\n———\n[5] Last note."))
        try checkInvariants(rtf)
        let markdown = try MarkdownBook(url: directory.write(Self.markdownNotesFixture, named: "notes.md"))
        #expect(try markdown.chapter(at: 0).text.hasSuffix(
            "———\n[1] On the title.\n[2] The first note, lazily continued.\nWith a second paragraph[3].\n[3] Bold note.\n[4] Started on the next line."))
        try checkInvariants(markdown)
    }

    @Test func damagedRTF() throws {
        let inputs = Self.inputs(from: Self.rtfFixture, tokens: Self.rtfTokens, seed: 0xF0F0 ^ Self.seed, count: Self.iterations)
        try exercise(inputs, named: "fuzz.rtf") { try RTFBook(url: $0) }
    }

    @Test func damagedHTML() throws {
        let inputs = Self.inputs(from: Self.htmlFixture, tokens: Self.htmlTokens, seed: 0xE1E1 ^ Self.seed, count: Self.iterations)
        try exercise(inputs, named: "fuzz.html") { try HTMLBook(url: $0) }
    }

    @Test func damagedMarkdown() throws {
        let inputs = Self.inputs(from: Self.markdownFixture, tokens: Self.markdownTokens, seed: 0xD2D2 ^ Self.seed, count: Self.iterations)
        try exercise(inputs, named: "fuzz.md") { try MarkdownBook(url: $0) }
    }

    @Test func sniffersTakeAnyBytes() {
        var rng = SplitMix64(seed: 77)
        for _ in 0..<2_000 {
            let count = Int.random(in: 0...200, using: &rng)
            var bytes = (0..<count).map { _ in UInt8.random(in: 0...255, using: &rng) }
            if Bool.random(using: &rng) { bytes = Array("<!--<html <?xml <!DOCTYPE {\\rtf".utf8.shuffled(using: &rng)) + bytes }
            _ = HTMLBook.matches(head: Data(bytes))
            _ = RTFBook.matches(head: Data(bytes))
            _ = EmbeddedResources.decode("data:" + String(decoding: bytes, as: UTF8.self))
            _ = Data(bytes).withUnsafeBytes { RTFInput.openGroups(in: $0.bindMemory(to: UInt8.self)) }
            _ = RTFFontTable.neutralized(Data(#"{\rtf1{\fonttbl{\f0 "#.utf8) + Data(bytes))
        }
        for prefix in stride(from: 0, through: Self.htmlFixture.utf8.count, by: 7) {
            _ = HTMLBook.matches(head: Data(Self.htmlFixture.utf8.prefix(prefix)))
        }
    }

    // MARK: Deep and long input

    @Test func deeplyNestedInput() throws {
        let directory = try TemporaryDirectory()
        // Unclosed groups beyond what is closed for a cut-off file: refused, not crashed.
        let unclosed = #"{\rtf1 "# + String(repeating: #"{\b "#, count: 50_000) + "x"
        #expect(throws: BookImportError.self) { try RTFBook(url: directory.write(unclosed, named: "unclosed.rtf")) }
        // Closed groups nested deeper than any document: refused, not given to the reader.
        let nested = #"{\rtf1 "# + String(repeating: "{", count: 100_000) + "deep" + String(repeating: "}", count: 100_000) + "}"
        #expect(throws: BookImportError.self) { try RTFBook(url: directory.write(nested, named: "nested.rtf")) }

        // The parsers stop descending at 256 levels: what is deeper is lost, the rest kept.
        let html = "<html><body><p>Shallow.</p>" + String(repeating: "<div>", count: 100_000) + "deep" + "</body></html>"
        let htmlBook = try HTMLBook(url: directory.write(html, named: "deep.html"))
        #expect(try htmlBook.fullText().hasPrefix("Shallow."))
        try checkInvariants(htmlBook)

        let markdown = String(repeating: ">", count: 20_000) + " deep\n" + String(repeating: "- ", count: 10_000) + "list\n"
            + String(repeating: "*", count: 20_000) + "x" + String(repeating: "[", count: 20_000)
        let markdownBook = try MarkdownBook(url: directory.write(markdown, named: "deep.md"))
        try checkInvariants(markdownBook)

        // Lines of lazy continuation text after a deep quote: each one would carry every level
        // (before the depth was limited, this took the parser about 5 s and 1.3 GB).
        let line = "The rain kept falling on the old stone bridge, and nobody in the village minded it.\n"
        let lazy = "# Chapter 0\n\n" + String(repeating: ">", count: 10_000) + " start\n" + String(repeating: line, count: 2_000)
        let clock = ContinuousClock()
        var lazyBook: MarkdownBook?
        let elapsed = try clock.measure { lazyBook = try MarkdownBook(url: directory.write(lazy, named: "lazy.md")) }
        #expect(elapsed < .seconds(3))
        try checkInvariants(try #require(lazyBook))
    }

    @Test func oversizedDataURIsAreDropped() {
        let big = "data:image/png;base64," + String(repeating: "A", count: (EmbeddedResources.maxResourceBytes / 3 + 10) * 4)
        #expect(EmbeddedResources.decode(big) == nil)
        #expect(EmbeddedResources.decode("data:image/svg+xml,<svg/>") == nil)
        #expect(EmbeddedResources.decode("data:image/png;base64,AAAA") == nil)   // not a PNG inside
        #expect(EmbeddedResources.decode(Sample.pngDataURI)?.0 == .image(fileExtension: "png"))
        #expect(EmbeddedResources.decode("data:text/css,p%20%7B%7D")?.1 == Data("p {}".utf8))
        #expect(EmbeddedResources.decode("images/a.png") == nil)
    }
}
