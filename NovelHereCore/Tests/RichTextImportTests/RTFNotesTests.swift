import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

/// Footnotes and endnotes of RTF documents (`RTFNotes`), which the system's reader drops: kept
/// as DOCX keeps them, "[n]" raised in the text and the notes after the chapter.
@Suite struct RTFNotesTests {
    private func open(_ rtf: String) throws -> RTFBook {
        let directory = try TemporaryDirectory()
        return try RTFBook(url: directory.write(rtf, named: "notes.rtf"))
    }

    /// A footnote as Word writes one: the reference mark and the note group in one raised
    /// group, the note opening with its own mark.
    private static func footnote(_ text: String, endnote: Bool = false) -> String {
        #"{\cs16\super \chftn {\footnote "# + (endnote ? #"\ftnalt "# : "")
            + #"\pard\plain \s15\fi0\f0\fs20 {\cs16\super \chftn } "# + text + "}}"
    }

    private static func paragraph(_ text: String) -> String {
        #"\pard\fi480\plain\f0\fs24\cf3 "# + text + #"\par"# + "\n"
    }

    @Test func footnotesFollowTheChapterAsDOCXHasThem() throws {
        let rtf = RTF.document(
            Self.paragraph("The ship left at dawn" + Self.footnote(#"The {\i Albatross}, a {\b two-masted} brig."#) + ". Nobody waved.")
                + Self.paragraph("The harbor emptied" + Self.footnote("Every boat but one.") + " by noon."))
        let book = try open(rtf)
        #expect(book.chapterCount == 1)
        let chapter = try book.chapter(at: 0)
        #expect(chapter.text == """
            The ship left at dawn[1]. Nobody waved.
            The harbor emptied[2] by noon.
            ———
            [1] The Albatross, a two-masted brig.
            [2] Every boat but one.
            """)
        #expect(chapter.texts(of: .superscript) == ["[1]", "[2]", "[1]", "[2]"])
        #expect(chapter.texts(of: .textScale(0.85)) == ["———\n[1] The Albatross, a two-masted brig.\n[2] Every boat but one."])
        #expect(chapter.texts(of: .noIndent) == ["———\n[1] The Albatross, a two-masted brig.\n[2] Every boat but one."])
        // The note keeps what differs from the body; its own smaller size is the notes' size.
        #expect(chapter.texts(of: .emphasis) == ["Albatross"])
        #expect(chapter.texts(of: .strong) == ["two-masted"])
        #expect(!chapter.styleRuns.contains { $0.kind == .textScale(0.83) })
        try checkInvariants(book)
    }

    @Test func endnotesAndFootnotesAreOneSeriesInTheChapterOfTheirReference() throws {
        var body = ""
        for (index, title) in ["Departure", "The River"].enumerated() {
            body += #"\pard\qc\plain\f0\fs40 Chapter \#(index + 1): \#(title)\par"# + "\n"
            body += Self.paragraph("First words of chapter \(index + 1)" + Self.footnote("A footnote of \(index + 1).") + ".")
            body += Self.paragraph("Closing words" + Self.footnote("An endnote of \(index + 1).", endnote: true) + ".")
        }
        let book = try open(RTF.document(body))
        #expect(book.chapterCount == 2)
        #expect(book.toc.map(\.title) == ["Chapter 1: Departure", "Chapter 2: The River"])
        #expect(try book.chapter(at: 0).text.hasSuffix("———\n[1] A footnote of 1.\n[2] An endnote of 1."))
        #expect(try book.chapter(at: 1).text == """
            Chapter 2: The River
            First words of chapter 2[3].
            Closing words[4].
            ———
            [3] A footnote of 2.
            [4] An endnote of 2.
            """)
        try checkInvariants(book)
    }

    @Test func aCustomMarkStaysAndNamesNoNumberInTheText() throws {
        // The author typed "*" as the mark: the text keeps it, and the note opens with its number.
        let rtf = RTF.document(
            Self.paragraph(#"Marked by hand{\super *}{\footnote \pard\plain\f0\fs20 {\super *} A typed mark.}, then numbered"#
                + Self.footnote("Numbered.") + "."))
        let chapter = try open(rtf).chapter(at: 0)
        #expect(chapter.text == """
            Marked by hand*, then numbered[2].
            ———
            [1] * A typed mark.
            [2] Numbered.
            """)
        #expect(chapter.texts(of: .superscript) == ["*", "[2]", "[1]", "*", "[2]"])
    }

    @Test func aNoteInAHeadingStaysOutOfItsTitle() throws {
        var body = ""
        for index in 1...2 {
            body += #"\pard\plain\f0\fs40 Chapter \#(index)"# + Self.footnote("About chapter \(index).") + #"\par"# + "\n"
            body += Self.paragraph("Text of chapter \(index).")
        }
        let book = try open(RTF.document(body))
        #expect(book.toc.map(\.title) == ["Chapter 1", "Chapter 2"])
        #expect(try book.chapter(at: 0).text == "Chapter 1[1]\nText of chapter 1.\n———\n[1] About chapter 1.")
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 1)) == ["Chapter 2[2]"])
    }

    @Test func notesWithNestedGroupsParagraphsAndOtherNotesInside() throws {
        // A note with two paragraphs, nested groups, an escaped brace and a note inside it
        // (which Word never writes): the inner note is dropped, the outer kept whole.
        let note = #"\pard\plain\f0\fs20 {\cs16\super \chftn } First {\b bold {\i and slanted}} \} part.\par "#
            + #"\pard\plain\f0\fs20 Second part{\footnote \chftn Inner.}.\par"#
        let rtf = RTF.document(Self.paragraph(#"Text{\super \chftn}{\footnote "# + note + "} after."))
        let chapter = try open(rtf).chapter(at: 0)
        #expect(chapter.text == "Text[1] after.\n———\n[1] First bold and slanted } part.\nSecond part.")
        #expect(chapter.texts(of: .strong) == ["bold and slanted"])
        #expect(chapter.texts(of: .emphasis) == ["and slanted"])
    }

    @Test func aFileCutInsideANoteKeepsTheTextAndTheNote() throws {
        let rtf = #"{\rtf1\ansi{\fonttbl{\f0 Helvetica;}}\pard\plain Before the cut"#
            + #"{\super\chftn{\footnote\pard\plain {\super\chftn} The note was cut"#
        let chapter = try open(rtf).chapter(at: 0)
        #expect(chapter.text == "Before the cut[1]\n———\n[1] The note was cut")
    }

    @Test func aDocumentWithoutNotesIsReadAsBefore() throws {
        // Separator and continuation notices are no notes; neither is text that names them.
        let rtf = RTF.document(
            #"{\*\ftnsep \chftnsep}{\*\ftnsepc \chftnsepc}"# + Self.paragraph(#"Words about \\footnote marks, \{\\footnote\}."#))
        let input = try #require(try RTFInput.prepared(Data(rtf.utf8)))
        #expect(input.notes.isEmpty)
        #expect(try open(rtf).chapter(at: 0).text == #"Words about \footnote marks, {\footnote}."#)
    }

    @Test func notesBeyondTheCapsAreLeftToTheReader() throws {
        // A note group larger than the cap stays in the text, where the reader drops it.
        let big = String(repeating: "x", count: RTFNotes.maxNoteBytes + 1)
        let rtf = RTF.document(Self.paragraph("A" + Self.footnote("Kept.") + " B" + Self.footnote(big) + " C" + Self.footnote("Also kept.")))
        let chapter = try open(rtf).chapter(at: 0)
        #expect(chapter.text == "A[1] B C[2]\n———\n[1] Kept.\n[2] Also kept.")

        // Past the count cap, notes are dropped as before; the work stays linear.
        let count = RichDocument.maxNotes + 50
        let many = (0..<count).map { Self.paragraph("w\($0)" + Self.footnote("n\($0)")) }.joined()
        let clock = ContinuousClock()
        var book: RTFBook?
        let elapsed = try clock.measure { book = try open(RTF.document(many)) }
        print("\(count) RTF notes: \(elapsed)")
        let text = try #require(book).fullText()
        #expect(text.contains("\nw\(RichDocument.maxNotes - 1)[\(RichDocument.maxNotes)]\nw\(RichDocument.maxNotes)\n"))
        #expect(text.hasSuffix("[\(RichDocument.maxNotes)] n\(RichDocument.maxNotes - 1)"))
        #expect(!text.contains("n\(RichDocument.maxNotes)"))
        try checkInvariants(try #require(book))
    }

    @Test func aNoteIsDecodedAsAtItsPlace() throws {
        // The note is set at the document's end, but its bytes are read in the font of the
        // groups around its reference: a GBK font here, in a Windows-1252 document.
        let font = RTF.document(
            #"{\pard\plain\f1 "# + RTF.gbk("中文") + #"{\super\chftn}{\footnote "# + RTF.gbk("注释") + #"}\par}"#, codePage: 1252)
        let fontText = try open(font).chapter(at: 0).text
        #expect(fontText == "中文[1]\n———\n[1] 注释")

        // A group around it reads two fallback bytes after each \uN; `\plain` and `\pard`, in
        // the text or in the note, keep that count.
        let fallbacks = RTF.document(
            #"{\pard\plain\uc2 Body "# + RTF.u(20013, fallback: #"\'d6\'d0"#) + #" end{\super\chftn}{\footnote Note "#
                + RTF.u(25991, fallback: #"\'ce\'c4"#) + " end}"
                + #"{\super\chftn}{\footnote \pard\plain A "# + RTF.u(20013, fallback: #"\'d6\'d0"#) + #" word}\par}"#
                + RTF.body("After 文."),
            codePage: 936)
        let fallbacksText = try open(fallbacks).chapter(at: 0).text
        #expect(fallbacksText == "Body 中 end[1][2]\nAfter 文.\n———\n[1] Note 文 end\n[2] A 中 word")

        // The font a group sets for its note stays in that note.
        let own = RTF.document(
            #"\pard\plain Before"# + #"{\super\chftn}{\footnote \f1 "# + RTF.gbk("注释") + "}" + #" after "#
                + #"{\super\chftn}{\footnote Second.}\par"#, codePage: 1252)
        let ownText = try open(own).chapter(at: 0).text
        #expect(ownText == "Before[1] after [2]\n———\n[1] 注释\n[2] Second.")
    }

    @Test func markersComeThroughTheReaderInAnyFont() throws {
        // In a symbol font, the reader maps letters and digits to symbols; the markers are
        // \uN characters, which it keeps.
        let fonts = #"{\fonttbl{\f0\fswiss Helvetica;}{\f1\ftech\fcharset2 Symbol;}}"#
        let rtf = RTF.document(
            #"\pard\plain\f0 Plain {\f1 abc"# + Self.footnote("In a symbol font.") + #"} text\par"#, fonts: fonts)
        let chapter = try open(rtf).chapter(at: 0)
        #expect(chapter.text.hasSuffix("———\n[1] In a symbol font."))
        #expect(chapter.texts(of: .superscript).first == "[1]")
    }
}
