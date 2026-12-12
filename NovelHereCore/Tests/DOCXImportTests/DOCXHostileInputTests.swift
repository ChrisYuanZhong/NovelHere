import CoreModel
import Foundation
import Testing
@testable import DOCXImport

/// Documents built to hurt: everything must end in a book or an error, never a crash or a hang.
@Suite struct DOCXHostileInputTests {
    @Test func deepNestingEnds() throws {
        let depth = 5_000
        let tables = String(repeating: "<w:tbl><w:tr><w:tc>", count: depth) + para("Deep cell.")
            + String(repeating: "</w:tc></w:tr></w:tbl>", count: depth)
        let links = p(String(repeating: "<w:hyperlink>", count: depth) + r("deep link") + String(repeating: "</w:hyperlink>", count: depth))
        let boxes = p(r("Box") + String(repeating: "<w:r><w:pict><v:shape><v:textbox><w:txbxContent><w:p>", count: depth)
            + r("inner") + String(repeating: "</w:p></w:txbxContent></v:textbox></v:shape></w:pict></w:r>", count: depth))
        // Text runs and the core properties are read with `LXNode.textContent`, which recurses.
        let nested = String(repeating: "<x>", count: depth) + "deep" + String(repeating: "</x>", count: depth)
        let text = p("<w:r><w:t>\(nested)</w:t></w:r>")
        for (index, body) in [tables, links, boxes, text].enumerated() {
            do {
                var builder = DOCXBuilder(body: para("Start.") + body)
                builder.core = index == 0 ? (nested, nested, nil) : nil
                let book = try builder.open()
                for index in 0..<book.chapterCount { _ = try book.chapter(at: index) }
            } catch is BookImportError {
                // Refusing is fine; crashing is not.
            }
        }
    }

    @Test func entitiesAreNeverExpanded() throws {
        var entities = "<!ENTITY lol0 \"lollol\">"
        for level in 1...9 {
            entities += "<!ENTITY lol\(level) \"\(String(repeating: "&lol\(level - 1);", count: 10))\">"
        }
        entities += "<!ENTITY secret SYSTEM \"file:///etc/hosts\">"
        var builder = DOCXBuilder(body: "")
        let document = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE w:document [\(entities)]>
            <w:document \(DOCXBuilder.namespaces)><w:body>\(para("Start &secret; &lol9; end."))</w:body></w:document>
            """
        builder.extraEntries = []
        let entries = builder.entries.map { entry in
            entry.name == "word/document.xml" ? (name: entry.name, data: Data(document.utf8)) : entry
        }
        do {
            let text = try DOCXFixture.open(try zip(entries)).chapter(at: 0).text
            #expect(text.utf16.count < 100)
            #expect(!text.contains("localhost"))
        } catch {
            #expect(error is BookImportError)
        }
    }

    /// A main document that inflates past the part cap is too large, not damaged.
    @Test func aMainDocumentOverThePartCapIsTooLarge() throws {
        let padding = String(repeating: " ", count: DOCXPackage.maxPartBytes)
        let builder = DOCXBuilder(body: para("Start.") + padding)
        #expect(throws: BookImportError.tooLarge(limitBytes: DOCXPackage.maxPartBytes)) { try builder.open() }
    }

    @Test func missingAndBrokenPartsAreSkipped() throws {
        var builder = DOCXBuilder(body: para("Body text.") + p(r("Ref") + "<w:r><w:footnoteReference w:id=\"9\"/></w:r>"))
        builder.styles = "<w:style w:type=\"paragraph\" w:styleId=\"Broken\"><w:basedOn w:val=\"Broken\"/></w:style><w:style"
        builder.numbering = "not xml"
        builder.footnotes = "<w:footnote w:id=\"1\"><w:p><w:r><w:t>Unused.</w:t></w:r></w:p></w:footnote>"
        builder.relationships = [
            ("rIdMissing", "image", "media/missing.png", false), ("rIdEscape", "image", "../../../../etc/hosts", false),
        ]
        let body = para("Body text.") + p(r("Ref") + "<w:r><w:footnoteReference w:id=\"9\"/></w:r>")
            + p("<w:r><w:pict><v:shape><v:imagedata r:id=\"rIdMissing\"/></v:shape></w:pict></w:r><w:r><w:pict><v:shape><v:imagedata r:id=\"rIdEscape\"/></v:shape></w:pict></w:r>" + r("Pictures."))
        builder.body = body
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.text == "Body text.\nRef\nPictures.")
        #expect(chapter.attachments.isEmpty)
    }

    @Test func manyNotesAndPicturesStayBounded() throws {
        let references = (1...300).map { "<w:r><w:footnoteReference w:id=\"\($0)\"/></w:r>" }.joined()
        var builder = DOCXBuilder(body: p(r("Many notes") + references))
        builder.footnotes = (1...300).map { "<w:footnote w:id=\"\($0)\"><w:p><w:r><w:footnoteRef/></w:r><w:r><w:t>Note.</w:t></w:r></w:p></w:footnote>" }.joined()
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.paragraphs.count == 302)
        #expect(chapter.paragraphs.last == "[300] Note.")
    }

    @Test func numbersBeyondAnIntAreIgnored() throws {
        // Finite as a Double, out of an Int's range: converting them would trap.
        let numbering = """
            <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="1e19"/><w:lvl w:ilvl="0"><w:start w:val="-9e99"/>\
            <w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl></w:abstractNum>
            <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
            """
        let body = [
            p(r("Sized", "<w:sz w:val=\"1e300\"/>") + r(" and plain body text.")),
            para("Indented.", properties: "<w:ind w:left=\"1e19\" w:firstLine=\"-1e19\" w:hanging=\"0x1p70\" w:firstLineChars=\"9e18\"/>"),
            para("Outline.", properties: "<w:outlineLvl w:val=\"9e99\"/>"),
            para("Item.", properties: "<w:numPr><w:ilvl w:val=\"-1e300\"/><w:numId w:val=\"1\"/></w:numPr>"),
        ].joined()
        var builder = DOCXBuilder(body: body)
        builder.numbering = numbering
        let book = try builder.open()
        let chapter = try book.chapter(at: 0)
        #expect(chapter.paragraphs == ["Sized and plain body text.", "Indented.", "Outline.", "1. Item."])
        #expect(!chapter.styleRuns.contains { if case .textScale = $0.kind { true } else { false } })
        #expect(DOCXMarkup.integer("1e19") == nil)
        #expect(DOCXMarkup.integer("-1e300") == nil)
        #expect(DOCXMarkup.integer("720.6") == 720)
        #expect(DOCXMarkup.integer("-120") == -120)
    }

    @Test func overlongListLevelTextIsNotRepeated() throws {
        // A level text is a few characters; one of thousands, copied into every item, would
        // multiply a small file into gigabytes of text.
        let numbering = """
            <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/>\
            <w:lvlText w:val="\(String(repeating: "A", count: 10_000))%1"/></w:lvl></w:abstractNum>
            <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
            """
        let item = "<w:numPr><w:numId w:val=\"1\"/></w:numPr>"
        var builder = DOCXBuilder(body: para("One", properties: item) + para("Two", properties: item))
        builder.numbering = numbering
        #expect(try builder.open().chapter(at: 0).paragraphs == ["1. One", "2. Two"])
    }

    @Test func noteReferencedFromManyChaptersIsWrittenOnce() throws {
        // Word ties a note to one reference; a file may repeat it in every chapter.
        var builder = DOCXBuilder(body: (1...3).map { number in
            para("Chapter \(number)", style: "Heading1") + p(r("Text \(number)") + "<w:r><w:footnoteReference w:id=\"1\"/></w:r>")
        }.joined())
        builder.styles = SampleDocument.styles
        builder.footnotes = "<w:footnote w:id=\"1\"><w:p><w:r><w:t>The shared note.</w:t></w:r></w:p></w:footnote>"
        let book = try builder.open()
        #expect(book.chapterCount == 3)
        #expect(try book.chapter(at: 0).paragraphs == ["Chapter 1", "Text 1[1]", "———", "[1] The shared note."])
        for index in 1..<3 {
            let chapter = try book.chapter(at: index)
            #expect(chapter.paragraphs == ["Chapter \(index + 1)", "Text \(index + 1)[1]"])
            #expect(chapter.texts(of: .superscript) == ["[1]"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func manyDistinctNotesTakeLinearTime() throws {
        // One chapter referring to many notes, and a notes part with many relationships: each
        // reference and each note costs the same however many there are.
        let count = 40_000
        let references = (1...count).map { "<w:r><w:footnoteReference w:id=\"\($0)\"/></w:r>" }.joined()
        var builder = DOCXBuilder(body: para("Chapter", style: "Heading1") + p(r("Notes") + references))
        builder.styles = SampleDocument.styles
        builder.footnotes = (1...count).map { "<w:footnote w:id=\"\($0)\"><w:p><w:r><w:t>N\($0)</w:t></w:r></w:p></w:footnote>" }.joined()
        let relationships = (1...4_000).map {
            "<Relationship Id=\"rId\($0)\" Type=\"\(DOCXBuilder.relationshipType)image\" Target=\"media/image1.png\"/>"
        }
        builder.media = [("word/media/image1.png", DOCXFixture.picturePNG)]
        builder.extraEntries = [("word/_rels/footnotes.xml.rels", Data(DOCXBuilder.relationshipsXML(relationships).utf8))]
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.paragraphs.count == count + 3)
        #expect(chapter.paragraphs.last == "[\(count)] N\(count)")
    }

    @Test func mutatedDocumentsThrowOrOpen() throws {
        let builder = SampleDocument.builder
        let original = Data(try #require(builder.entries.first { $0.name == "word/document.xml" }).data)
        var generator = SeededGenerator(seed: 0xD0C5)
        for round in 0..<150 {
            var document = original
            if round % 3 == 0 {
                document = document.prefix(Int.random(in: 0..<document.count, using: &generator))
            } else {
                for _ in 0..<Int.random(in: 1...10, using: &generator) {
                    let index = Int.random(in: 0..<document.count, using: &generator)
                    switch Int.random(in: 0..<4, using: &generator) {
                    case 0: document[index] = UInt8.random(in: 0...255, using: &generator)
                    case 1: document[index] = [UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "/"), UInt8(ascii: "\"")].randomElement(using: &generator)!
                    case 2: document.removeSubrange(index..<min(document.count, index + Int.random(in: 1...60, using: &generator)))
                    default: document.insert(contentsOf: document[index..<min(document.count, index + 80)], at: index)
                    }
                    if document.isEmpty { break }
                }
            }
            let entries = builder.entries.map { entry in
                entry.name == "word/document.xml" ? (name: entry.name, data: document) : entry
            }
            exercise(try zip(entries))
        }
    }

    @Test func mutatedArchivesThrowOrOpen() throws {
        let original = try SampleDocument.builder.archiveData()
        var generator = SeededGenerator(seed: 0x21B)
        for round in 0..<100 {
            var data = original
            if round % 4 == 0 {
                data = data.prefix(Int.random(in: 0..<data.count, using: &generator))
            } else {
                for _ in 0..<Int.random(in: 1...6, using: &generator) {
                    data[Int.random(in: 0..<data.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
                }
            }
            exercise(data)
        }
    }

    private func exercise(_ data: Data) {
        do {
            let book = try DOCXFixture.open(data)
            for index in 0..<book.chapterCount {
                let chapter = try book.chapter(at: index)
                #expect(TextNormalizer.isNormalized(chapter.text))
                for run in chapter.styleRuns {
                    #expect(run.range.lowerBound >= 0 && run.range.upperBound <= chapter.text.utf16.count)
                }
                for attachment in chapter.attachments { _ = try? book.resource(named: attachment.resourceName) }
            }
            for entry in book.toc {
                #expect(entry.chapterIndex < book.chapterCount)
            }
        } catch {
            #expect(error is BookImportError)
        }
    }
}
