import CoreModel
import Foundation
import Testing
@testable import FB2Import

@Suite struct FB2BookTests {
    static let bodies = """
        <body>
          <title><p>Anna K. Rowe</p><p>The Harbor Road</p></title>
          <epigraph><p>All roads lead to the sea.</p><text-author>Old saying</text-author></epigraph>
          <section id="ch1">
            <title><p>Chapter One</p><p>The Pier</p></title>
            <p>The boat came in at dawn. <emphasis>Nobody</emphasis> was
               waiting.</p>
            <p>She carried a <strong>heavy</strong> case up the <strikethrough>old</strikethrough> steps,
               H<sub>2</sub>O, the 1<sup>st</sup> time<a l:href="#n1" type="note">[1]</a>.</p>
            <subtitle>* * *</subtitle>
            <section id="ch1-1">
              <title><p>Morning</p></title>
              <p>Gulls circled the masts.</p>
              <section><title><p>Noon</p></title><p>The sun rose high.</p></section>
            </section>
          </section>
          <section>
            <title><p>Chapter Two</p></title>
            <poem>
              <title><p>Song of the Tide</p></title>
              <stanza><v>The tide comes in,</v><v>the tide goes out.</v></stanza>
              <stanza><v>And we remain.</v></stanza>
              <text-author>R. Hale</text-author>
            </poem>
            <cite><p>A quoted letter.</p><text-author>A friend</text-author></cite>
            <p>Picture: <image l:href="#picture.png"/> inline.</p>
            <image l:href="#picture.png" alt="The harbor"/>
            <empty-line/>
            <image l:href="http://example.com/remote.png"/>
            <table><tr><th>Name</th><th>Age</th></tr><tr><td>Rowe</td><td>30</td></tr></table>
          </section>
        </body>
        <body name="notes">
          <title><p>Notes</p></title>
          <section id="n1"><title><p>1</p></title><p>A note about steps.</p></section>
        </body>
        """

    static var document: String {
        FB2Fixture.document(
            bodies: bodies,
            binaries: FB2Fixture.binary(id: "cover.png", FB2Fixture.coverPNG)
                + FB2Fixture.binary(id: "picture.png", FB2Fixture.picturePNG))
    }

    @Test func metadataComesFromTitleInfoAndDocumentID() throws {
        let book = try FB2Fixture.open(Self.document)
        #expect(book.metadata.title == "The Harbor Road")
        #expect(book.metadata.author == "Anna K. Rowe, Quill")
        #expect(book.metadata.language == "en")
        #expect(book.metadata.identifier == "3F2504E0-4F89-11D3-9A0C-0305E82C3301")
        #expect(book.metadata.coverResource == "cover.png")
        #expect(try book.resource(named: "cover.png") == FB2Fixture.coverPNG)
    }

    @Test func missingTitleFallsBackToTheFileName() throws {
        let document = FB2Fixture.document(description: "<description/>", bodies: "<body><section><p>Text.</p></section></body>")
        let book = try FB2Fixture.open(document, fileName: "harbor.fb2")
        #expect(book.metadata.title.hasSuffix("harbor"))
        #expect(book.metadata.author == nil)
        #expect(book.metadata.coverResource == nil)
    }

    @Test func chaptersAreTheFrontTextTopLevelSectionsAndNotes() throws {
        let book = try FB2Fixture.open(Self.document)
        #expect(book.chapterCount == 4)
        let front = try book.chapter(at: 0)
        #expect(front.paragraphs == ["Anna K. Rowe", "The Harbor Road", "All roads lead to the sea.", "Old saying"])
        #expect(front.title == "Anna K. Rowe The Harbor Road")
        #expect(front.isFrontMatter)
        #expect(front.texts(of: .heading(level: 1)) == ["Anna K. Rowe\nThe Harbor Road"])
        #expect(front.texts(of: .block(.quote, accent: nil)) == ["All roads lead to the sea.\nOld saying"])
        #expect(front.texts(of: .alignment(.trailing)) == ["Old saying"])

        let one = try book.chapter(at: 1)
        #expect(one.title == "Chapter One The Pier")
        #expect(!one.isFrontMatter)
        #expect(one.paragraphs == [
            "Chapter One", "The Pier", "The boat came in at dawn. Nobody was waiting.",
            "She carried a heavy case up the old steps, H2O, the 1st time[1].", "* * *",
            "Morning", "Gulls circled the masts.", "Noon", "The sun rose high.",
        ])
        #expect(one.texts(of: .heading(level: 1)) == ["Chapter One\nThe Pier"])
        #expect(one.texts(of: .heading(level: 2)) == ["Morning"])
        #expect(one.texts(of: .heading(level: 3)) == ["Noon"])

        let notes = try book.chapter(at: 3)
        #expect(notes.title == "Notes")
        #expect(notes.paragraphs == ["Notes", "1", "A note about steps."])
        #expect(notes.texts(of: .heading(level: 1)) == ["Notes"])
        #expect(notes.texts(of: .strong) == ["1"])
        #expect(throws: BookImportError.chapterOutOfRange(4)) { try book.chapter(at: 4) }
    }

    @Test func tocHoldsEveryTitledSectionAtItsOffset() throws {
        let book = try FB2Fixture.open(Self.document)
        let one = try book.chapter(at: 1)
        let morning = try #require(one.text.utf16Range(of: "Morning")).lowerBound
        let noon = try #require(one.text.utf16Range(of: "Noon")).lowerBound
        #expect(book.toc == [
            TOCEntry(title: "Anna K. Rowe The Harbor Road", level: 0, chapterIndex: 0),
            TOCEntry(title: "Chapter One The Pier", level: 0, chapterIndex: 1),
            TOCEntry(title: "Morning", level: 1, chapterIndex: 1, utf16Offset: morning),
            TOCEntry(title: "Noon", level: 2, chapterIndex: 1, utf16Offset: noon),
            TOCEntry(title: "Chapter Two", level: 0, chapterIndex: 2),
            TOCEntry(title: "Notes", level: 0, chapterIndex: 3),
        ])
    }

    @Test func inlineMarkupBecomesRuns() throws {
        let one = try FB2Fixture.open(Self.document).chapter(at: 1)
        #expect(one.texts(of: .emphasis) == ["Nobody"])
        #expect(one.texts(of: .strong) == ["heavy", "* * *"])
        #expect(one.texts(of: .strikethrough) == ["old"])
        #expect(one.texts(of: .subscript) == ["2"])
        #expect(one.texts(of: .superscript) == ["st", "[1]"])
        #expect(one.texts(of: .alignment(.center)) == ["* * *"])
    }

    @Test func poemsCitesAndTablesKeepTheirShape() throws {
        let two = try FB2Fixture.open(Self.document).chapter(at: 2)
        #expect(two.paragraphs == [
            "Chapter Two", "Song of the Tide", "The tide comes in,", "the tide goes out.", "And we remain.", "R. Hale",
            "A quoted letter.", "A friend", "Picture: \u{FFFC} inline.", "\u{FFFC}", "Name", "Age", "Rowe", "30",
        ])
        let poem = "Song of the Tide\nThe tide comes in,\nthe tide goes out.\nAnd we remain.\nR. Hale"
        #expect(two.texts(of: .block(.quote, accent: nil)) == [poem, "A quoted letter.\nA friend"])
        #expect(two.texts(of: .noIndent) == [poem])
        #expect(two.texts(of: .alignment(.trailing)) == ["R. Hale", "A friend"])
        #expect(two.texts(of: .strong) == ["Song of the Tide", "Name", "Age"])
    }

    @Test func imagesAreAttachmentsNamedByBinaryID() throws {
        let book = try FB2Fixture.open(Self.document)
        let two = try book.chapter(at: 2)
        #expect(two.attachments.map(\.resourceName) == ["picture.png", "picture.png"])
        #expect(two.attachments.last?.altText == "The harbor")
        for attachment in two.attachments {
            let placeholder = two.text.utf16[two.text.utf16.index(two.text.utf16.startIndex, offsetBy: attachment.utf16Offset)]
            #expect(placeholder == 0xFFFC)
        }
        #expect(try book.resource(named: "picture.png") == FB2Fixture.picturePNG)
        #expect(throws: BookImportError.resourceNotFound("remote.png")) { try book.resource(named: "remote.png") }
    }

    @Test func noteLinksAreRaisedAndBareNumbersBracketed() throws {
        // FB2 marks a note reference with type="note", often as a bare number: raised, and
        // bracketed so listening leaves it out as it does "[1]" (BuiltInTTSRules).
        let bodies = """
            <body><section><p>The steps<a l:href="#n1" type="note">1</a> were old\
            <a l:href="#n2" type="note">[2]</a>, worn<a xlink:href="#n3" type="note"><sup> 13 </sup></a>, \
            uneven<a l:href="#n4" type="note">*</a> and <a l:href="http://example.com/">steep</a>\
            <sup><a l:href="#n5" type="note">5</a></sup>.</p></section></body>
            <body name="notes"><section id="n1"><p>One.</p></section></body>
            """
        let chapter = try FB2Fixture.open(FB2Fixture.document(bodies: bodies)).chapter(at: 0)
        #expect(chapter.text == "The steps[1] were old[2], worn[13], uneven* and steep[5].")
        #expect(chapter.texts(of: .superscript) == ["[1]", "[2]", "[13]", "*", "[5]"])
    }

    @Test func notesBodyWithoutTitleIsCalledNotes() throws {
        let bodies = """
            <body><section><title><p>One</p></title><p>Text<a l:href="#n1" type="note">1</a>.</p></section></body>
            <body name="comments"><section id="n1"><title><p>1</p></title><p>Comment.</p></section></body>
            """
        let book = try FB2Fixture.open(FB2Fixture.document(bodies: bodies))
        #expect(book.chapterCount == 2)
        #expect(try book.chapter(at: 0).text == "One\nText[1].")
        let notes = try book.chapter(at: 1)
        #expect(notes.title == "Notes")
        #expect(notes.text == "1\nComment.")
        #expect(book.toc.map(\.title) == ["One", "Notes"])
    }

    @Test func untitledNotesAreNamedInTheBooksLanguage() {
        #expect(FB2Converter.notesTitle(language: "zh") == "注释")
        #expect(FB2Converter.notesTitle(language: "zh-CN") == "注释")
        #expect(FB2Converter.notesTitle(language: "ZH_tw") == "注释")
        #expect(FB2Converter.notesTitle(language: "zh-Hant-TW") == "注释")
        #expect(FB2Converter.notesTitle(language: "ja") == "注")
        #expect(FB2Converter.notesTitle(language: "ja-JP") == "注")
        #expect(FB2Converter.notesTitle(language: "en") == "Notes")
        #expect(FB2Converter.notesTitle(language: "ru") == "Notes")
        // Zhuang, not Chinese; no language at all.
        #expect(FB2Converter.notesTitle(language: "zha") == "Notes")
        #expect(FB2Converter.notesTitle(language: "") == "Notes")
        #expect(FB2Converter.notesTitle(language: nil) == "Notes")
    }

    @Test func aChineseBooksUntitledNotesAreCalledZhushi() throws {
        let description = """
            <description><title-info><book-title>港口之路</book-title><lang>zh</lang></title-info></description>
            """
        let bodies = """
            <body><section><title><p>第一章</p></title><p>正文<a l:href="#n1" type="note">1</a>。</p></section></body>
            <body name="notes"><section id="n1"><title><p>1</p></title><p>注释内容。</p></section></body>
            <body name="comments"><title><p>评论</p></title><section id="c1"><p>评论内容。</p></section></body>
            """
        let book = try FB2Fixture.open(FB2Fixture.document(description: description, bodies: bodies))
        #expect(try book.chapter(at: 1).title == "注释")
        // A notes body's own title stays.
        #expect(try book.chapter(at: 2).title == "评论")
        #expect(book.toc.map(\.title) == ["第一章", "注释", "评论"])
    }

    @Test func singleWrapperSectionIsDescendedInto() throws {
        let bodies = """
            <body>
              <section>
                <title><p>Part One</p></title>
                <epigraph><p>Begin.</p></epigraph>
                <section><title><p>First</p></title><p>A.</p></section>
                <section><title><p>Second</p></title><p>B.</p><section><title><p>Inner</p></title><p>C.</p></section></section>
              </section>
            </body>
            """
        let book = try FB2Fixture.open(FB2Fixture.document(bodies: bodies))
        #expect(book.chapterCount == 3)
        let front = try book.chapter(at: 0)
        #expect(front.text == "Part One\nBegin.")
        #expect(front.texts(of: .heading(level: 1)) == ["Part One"])
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["First"])
        let second = try book.chapter(at: 2)
        #expect(second.texts(of: .heading(level: 3)) == ["Inner"])
        let inner = try #require(second.text.utf16Range(of: "Inner")).lowerBound
        #expect(book.toc == [
            TOCEntry(title: "Part One", level: 0, chapterIndex: 0),
            TOCEntry(title: "First", level: 1, chapterIndex: 1),
            TOCEntry(title: "Second", level: 1, chapterIndex: 2),
            TOCEntry(title: "Inner", level: 2, chapterIndex: 2, utf16Offset: inner),
        ])
    }

    @Test func untitledWrapperKeepsItsSectionsAtTheTop() throws {
        let bodies = """
            <body><section>
              <section><title><p>First</p></title><p>A.</p></section>
              <section><p>Untitled.</p></section>
            </section></body>
            """
        let book = try FB2Fixture.open(FB2Fixture.document(bodies: bodies))
        #expect(book.chapterCount == 2)
        #expect(book.toc == [
            TOCEntry(title: "First", level: 0, chapterIndex: 0),
            TOCEntry(title: "", level: 0, chapterIndex: 1),
        ])
        #expect(try book.chapter(at: 1).title == "")
    }

    @Test func singleSectionWithTextIsOneChapter() throws {
        let bodies = "<body><section><title><p>Only</p></title><p>A.</p><section><title><p>Sub</p></title><p>B.</p></section></section></body>"
        let book = try FB2Fixture.open(FB2Fixture.document(bodies: bodies))
        #expect(book.chapterCount == 1)
        #expect(try book.chapter(at: 0).text == "Only\nA.\nSub\nB.")
        #expect(book.toc.map(\.title) == ["Only", "Sub"])
        #expect(book.toc.map(\.level) == [0, 1])
    }

    @Test func emptySectionsMakeNoChapters() throws {
        let bodies = "<body><section><title><p> </p></title></section><section><p>Text.</p></section><section/></body>"
        let book = try FB2Fixture.open(FB2Fixture.document(bodies: bodies))
        #expect(book.chapterCount == 1)
        #expect(book.toc == [TOCEntry(title: "", level: 0, chapterIndex: 0)])
    }

    @Test func bookWithoutTextIsMalformed() {
        let document = FB2Fixture.document(bodies: "<body><section><empty-line/></section></body>")
        #expect(throws: BookImportError.noText) { try FB2Fixture.open(document) }
        let notesOnly = FB2Fixture.document(bodies: "<body name=\"notes\"><section><p>Note.</p></section></body>")
        #expect(throws: BookImportError.malformed("no body")) { try FB2Fixture.open(notesOnly) }
    }

    @Test func entitiesFromTheDocumentsDTDAreKeptAsText() throws {
        let document = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE FictionBook [<!ENTITY hero "Captain Vale">]>
            <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
            <body><section><p>&hero; sailed &amp; &laquo;returned&raquo;.</p></section></body>
            </FictionBook>
            """
        #expect(try FB2Fixture.open(document).chapter(at: 0).text == "Captain Vale sailed & «returned».")
    }
}
