import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

/// GitHub-style footnotes in Markdown (`MarkdownFootnotes`), which Foundation's parser leaves
/// as text: kept as DOCX keeps its notes, "[n]" raised in the text and the notes after the
/// chapter that first refers to them.
@Suite struct MarkdownFootnotesTests {
    private func open(_ markdown: String) throws -> MarkdownBook {
        let directory = try TemporaryDirectory()
        return try MarkdownBook(url: directory.write(markdown, named: "notes.md"))
    }

    @Test func notesFollowTheChapterThatFirstRefersToThem() throws {
        let markdown = """
            # Chapter One

            The ship left at dawn[^ship]. Nobody waved[^2].

            # Chapter Two

            The harbor emptied[^harbor] by noon, as the first note said[^SHIP].

            [^ship]: The *Albatross*, a **two-masted** brig.
            [^2]: Not even the harbormaster.
            [^harbor]: Every boat but one.

                It stayed for repairs.
            [^unused]: Never referred to.
            """
        let book = try open(markdown)
        #expect(book.chapterCount == 2)
        #expect(book.toc.map(\.title) == ["Chapter One", "Chapter Two"])
        let one = try book.chapter(at: 0)
        #expect(one.text == """
            Chapter One
            The ship left at dawn[1]. Nobody waved[2].
            ———
            [1] The Albatross, a two-masted brig.
            [2] Not even the harbormaster.
            """)
        #expect(one.texts(of: .superscript) == ["[1]", "[2]", "[1]", "[2]"])
        #expect(one.texts(of: .emphasis) == ["Albatross"])
        #expect(one.texts(of: .strong) == ["two-masted"])
        let notes = "———\n[1] The Albatross, a two-masted brig.\n[2] Not even the harbormaster."
        #expect(one.texts(of: .textScale(0.85)) == [notes])
        #expect(one.texts(of: .noIndent) == [notes])
        // A note referred to again is not written again; an unused definition is dropped.
        #expect(try book.chapter(at: 1).text == """
            Chapter Two
            The harbor emptied[3] by noon, as the first note said[1].
            ———
            [3] Every boat but one.
            It stayed for repairs.
            """)
        #expect(try !book.fullText().contains("Never referred to"))
        try checkInvariants(book)
    }

    @Test func codeEscapesAndUndefinedLabelsKeepTheirText() throws {
        let markdown = """
            Text with `[^1]` in code, ``a [^1] ` tick``, an undefined [^nope], an escaped \\[^1], a real one[^1].

            ```
            [^1] in a fence
            [^1]: not a definition in a fence
            ```

                [^1] in indented code

            <div>
            [^1] in an HTML block
            </div>

            [^1]: The note.
            """
        let chapter = try open(markdown).chapter(at: 0)
        #expect(chapter.text == """
            Text with [^1] in code, a [^1] ` tick, an undefined [^nope], an escaped [^1], a real one[1].
            [^1] in a fence
            [^1]: not a definition in a fence
            [^1] in indented code
            [^1] in an HTML block
            ———
            [1] The note.
            """)
        #expect(chapter.texts(of: .superscript) == ["[1]", "[1]"])
    }

    @Test func definitionsContinueLazilyAndOverIndentedLines() throws {
        let markdown = """
            A paragraph[^long] and a list:

            - an item with a note[^item]

            [^long]: The first line
            runs on here.

                A second paragraph with *emphasis* and `code`.

                - a list in a note

                ```
                code in a note
                ```

            [^item]:
                Text that starts on the next line.

            After the notes.
            """
        let chapter = try open(markdown).chapter(at: 0)
        #expect(chapter.text == """
            A paragraph[1] and a list:
            • an item with a note[2]
            After the notes.
            ———
            [1] The first line runs on here.
            A second paragraph with emphasis and code.
            • a list in a note
            code in a note
            [2] Text that starts on the next line.
            """)
        #expect(chapter.texts(of: .emphasis) == ["emphasis"])
        #expect(chapter.texts(of: .block(.box, accent: nil)) == ["code in a note"])
    }

    @Test func numberedByFirstReferenceAndReferredToFromNotes() throws {
        let markdown = """
            Second defined, first referred to[^b]. Then the other[^a], then again[^b].

            [^a]: The other note, which points back[^b] and to a note nobody else names[^c].
            [^b]: The first note.
            [^c]: Only a note refers to this one.
            """
        let chapter = try open(markdown).chapter(at: 0)
        #expect(chapter.text == """
            Second defined, first referred to[1]. Then the other[2], then again[1].
            ———
            [1] The first note.
            [2] The other note, which points back[1] and to a note nobody else names[^c].
            """)
        #expect(chapter.texts(of: .superscript) == ["[1]", "[2]", "[1]", "[1]", "[2]", "[1]"])
    }

    @Test func aReferenceInAHeadingStaysOutOfItsTitle() throws {
        let markdown = """
            # The Book[^title]

            ## Chapter 1[^one]

            Text one.

            ## Chapter 2

            Text two.

            [^title]: About the title.
            [^one]: About chapter one.
            """
        let book = try open(markdown)
        #expect(book.metadata.title == "The Book")
        #expect(book.toc.map(\.title) == ["", "Chapter 1", "Chapter 2"])
        #expect(try book.chapter(at: 0).text == "The Book[1]\n———\n[1] About the title.")
        #expect(try book.chapter(at: 1).text == "Chapter 1[2]\nText one.\n———\n[2] About chapter one.")
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["Chapter 1[2]"])
    }

    @Test func notesReachAcrossPieces() throws {
        var markdown = "The first words[^first].\n\n"
        for index in 0..<40 { markdown += "Paragraph \(index) with a note[^n\(index % 3)] and some words in it.\n\n" }
        markdown += "[^first]: The first note.\n[^n0]: Note zero.\n[^n1]: Note one.\n[^n2]: Note two.\n"
        let source = try MarkdownSource(Data(markdown.utf8))
        #expect(source.noteCount == 4)
        let numbers = [1: 1, 2: 2, 3: 3, 4: 4]
        #expect(source.noteInputs(numbers: numbers).map(\.number) == [1, 2, 3, 4])
        #expect(source.noteInputs(numbers: numbers).map(\.markdown) == ["The first note.", "Note zero.", "Note one.", "Note two."])
        func convert(_ pieces: [String]) throws -> RichDocument {
            var converter = MarkdownConverter(embedded: EmbeddedResources(), noteCount: source.noteCount)
            for piece in pieces { try converter.add(piece) }
            #expect(converter.noteNumbers == numbers)
            return converter.finish(notes: [1: RichDocument(text: "a"), 2: RichDocument(text: "b"), 3: RichDocument(text: "c"), 4: RichDocument(text: "d")])
        }
        let inputs = source.parserInputs(length: 200)
        #expect(inputs.count > 5)
        let whole = try convert([source.text])
        #expect(try convert(inputs) == whole)
        #expect(whole.notes.map(\.number) == [1, 2, 3, 4])
        #expect(whole.notes.map(\.references.count) == [1, 14, 13, 13])
        #expect(whole.text.hasPrefix("The first words[1].\nParagraph 0 with a note[2] and"))
    }

    @Test func aLineCutInsideAMarkerIsCutBeforeIt() throws {
        // One line longer than a piece may be, with no space to cut after: the cut never
        // falls inside a marker.
        let words = (0..<400).map { "word\($0)[^n]" }.joined()
        let source = try MarkdownSource(Data((words + "\n\n[^n]: The note.\n").utf8))
        for length in [100, 101, 102, 103, 104, 105] {
            let pieces = source.pieces(length: length)
            #expect(pieces.count > 4)
            for piece in pieces {
                let units = Array(piece.utf16)
                let opens = units.filter { $0 == NoteMarker.reference }.count
                let closes = units.filter { $0 == NoteMarker.end }.count
                #expect(opens == closes)
            }
        }
    }

    @Test func definitionsBeyondTheCapsStayText() throws {
        let long = String(repeating: "word ", count: MarkdownFootnotes.maxDefinitionLength / 5 + 10)
        let longText = try open("Short[^a] and long[^b].\n\n[^a]: Kept.\n[^b]: \(long)\n").fullText()
        #expect(longText.hasPrefix("Short[1] and long[^b].\n[^b]: word word"))
        #expect(longText.hasSuffix("word\n———\n[1] Kept."))

        // Past the count cap, definitions are left to the parser as they were before notes
        // were read (it takes "[^x]: y" for a link definition); the work stays linear.
        let count = RichDocument.maxNotes + 10
        var markdown = ""
        for index in 0..<count { markdown += "w\(index)[^\(index)]\n\n" }
        for index in 0..<count { markdown += "[^\(index)]: n\(index)\n" }
        let clock = ContinuousClock()
        var book: MarkdownBook?
        let elapsed = try clock.measure { book = try open(markdown) }
        print("\(count) Markdown notes: \(elapsed)")
        let text = try #require(book).fullText()
        let last = RichDocument.maxNotes - 1
        #expect(text.contains("\nw\(last)[\(RichDocument.maxNotes)]\nw\(last + 1)^\(last + 1)\n"))
        #expect(!text.contains("[\(RichDocument.maxNotes + 1)]"))
        #expect(text.hasSuffix("\n[\(RichDocument.maxNotes)] n\(last)"))
        try checkInvariants(try #require(book))
    }

    @Test func notesAreNumberedByTheReferencesTheTextKeeps() throws {
        // A picture by address is dropped, alt text and all, and so is an inline tag: a
        // reference there takes no number, and its note is left out unless the text refers
        // to it elsewhere.
        let markdown = """
            ![a picture[^pic]](picture.png) Text[^text] <span title="x[^tag]">inner</span> and[^both].

            Later ![again[^both]](other.png) and[^tag].

            [^pic]: About the picture.
            [^text]: About the text, see [^pic] and [^both].
            [^tag]: About the tag.
            [^both]: About both.
            """
        let chapter = try open(markdown).chapter(at: 0)
        #expect(chapter.text == """
            Text[1] inner and[2].
            Later and[3].
            ———
            [1] About the text, see [^pic] and [2].
            [2] About both.
            [3] About the tag.
            """)
        #expect(chapter.texts(of: .superscript) == ["[1]", "[2]", "[3]", "[1]", "[2]", "[2]", "[3]"])
    }

    @Test func notesUseTheFilesLinkDefinitions() throws {
        let markdown = """
            Text[^1] and [a link][site].

            [^1]: See [the site][site] and [the other][Other Site].

            [site]: http://example.com
            [other site]: http://example.org "Other"
            """
        #expect(try open(markdown).chapter(at: 0).text == "Text[1] and a link.\n———\n[1] See the site and the other.")

        // In a file parsed in pieces, the definition is far from the note.
        var long = "[site]: http://example.com\n\nText[^1].\n\n"
        for index in 0..<12_000 { long += "Paragraph \(index) of words that fill the file.\n\n" }
        long += "[^1]: See [the site][site].\n"
        #expect(long.utf8.count > 2 * MarkdownSource.pieceLength)
        #expect(try open(long).fullText().hasSuffix("———\n[1] See the site."))
    }

    @Test func referencesBeyondTheCapStayAsWritten() throws {
        // Every reference costs a marker, an anchor and a run: past the cap they stay text,
        // and a file of more references than it may have runs still opens.
        let count = 600_000
        let markdown = String(repeating: "word[^a] ", count: count) + "\n\n[^a]: The note.\n"
        let clock = ContinuousClock()
        var book: MarkdownBook?
        let elapsed = try clock.measure { book = try open(markdown) }
        print("\(count) Markdown references: \(elapsed)")
        // The text is cut into parts of 6,000 characters, which may fall inside a reference.
        let text = try #require(book).allChapters().map(\.text).joined()
        #expect(text.components(separatedBy: "[1]").count - 1 == RichDocument.maxReferences + 1)
        #expect(text.components(separatedBy: "[^a]").count - 1 == count - RichDocument.maxReferences)
        #expect(text.hasSuffix("———\n[1] The note."))
        try checkInvariants(try #require(book))

        // The cap is shared with the notes' own references.
        let crossed = "Body[^a][^b].\n\n[^a]: " + String(repeating: "x[^b] ", count: 10) + "\n[^b]: B.\n"
        let source = try MarkdownSource(Data(crossed.utf8), maxReferences: 6)
        #expect(source.text.hasPrefix("Body" + NoteMarker.reference(1) + NoteMarker.reference(2) + ".\n"))
        let inputs = source.noteInputs(numbers: [1: 1, 2: 2])
        #expect(inputs.map(\.number) == [1, 2])
        #expect(inputs[0].markdown == String(repeating: "x" + NoteMarker.reference(2) + " ", count: 4)
            + String(repeating: "x[^b] ", count: 6))
    }

    @Test func markerCharactersInTheFileAreText() throws {
        // A file may hold the characters a reference marker is made of: without notes they
        // are left as they are, and with notes only a marker of one of them counts.
        let forged = "\u{FFF9}\u{E001}\u{FFFB}"
        let plain = try open("Plain text \(forged) here.\n").chapter(at: 0)
        #expect(plain.text == "Plain text \(forged) here.")
        #expect(plain.styleRuns.isEmpty)
        let picture = try open("![alt \(forged)](data:image/png;base64,iVBORw0KGgo=) and text.\n").chapter(at: 0)
        #expect(picture.attachments.map(\.altText) == ["alt \(forged)"])
        let noted = try open("A note[^n] and \(forged)\u{FFF9}\u{E009}\u{FFFB}.\n\n[^n]: The note.\n").chapter(at: 0)
        #expect(noted.text.hasPrefix("A note[1] and [1]\u{FFF9}\u{E009}\u{FFFB}."))
    }

    @Test func aDocumentWithoutNotesIsUnchanged() throws {
        for markdown in ["No notes here [^ at all.\n\n[^]: empty label\n", "A caret ^ and [brackets].\n", "[^a b]: spaced\n"] {
            #expect(try MarkdownSource(Data(markdown.utf8)).text == markdown)
            var text = markdown
            #expect(MarkdownFootnotes(taking: &text).notes.isEmpty)
            #expect(text == markdown)
        }
    }
}
