import CoreModel
import Foundation
import Testing
@testable import FB2Import

/// Files built to hurt: everything must end in a book or an error, never a crash or a hang.
@Suite struct FB2HostileInputTests {
    @Test func binariesOverTheLimitAreLeftOut() throws {
        let big = Data(repeating: 0x41, count: 3_000)
        let document = FB2Fixture.document(
            bodies: "<body><section><p>Look: <image l:href=\"#big.png\"/>.</p><image l:href=\"#cover.png\"/></section></body>",
            binaries: FB2Fixture.binary(id: "cover.png", big) + FB2Fixture.binary(id: "big.png", big))
        var limits = FB2Book.Limits()
        limits.maxResourceBytes = 1_000
        let book = try FB2Fixture.open(Data(document.utf8), limits: limits)
        let chapter = try book.chapter(at: 0)
        #expect(chapter.text == "Look: .")
        #expect(chapter.attachments.isEmpty)
        #expect(book.metadata.coverResource == nil)
        #expect(throws: BookImportError.resourceNotFound("big.png")) { try book.resource(named: "big.png") }
    }

    @Test func binaryLargerThanTheParserTakesKeepsTheText() throws {
        // libxml2 stops at a text node over 10 MB without XML_PARSE_HUGE, which is not set
        // (base64 in lines, as files have it, is one): binaries are cut out before parsing,
        // so the whole of a large one, and the ones after it, survive.
        let huge = Data(repeating: 0x41, count: 9_000_000)
        let document = FB2Fixture.document(
            bodies: "<body><section><title><p>Kept</p></title><p>The story survives.</p></section></body>",
            binaries: FB2Fixture.binary(id: "huge.png", huge) + FB2Fixture.binary(id: "cover.png", FB2Fixture.coverPNG))
        let book = try FB2Fixture.open(document)
        #expect(try book.chapter(at: 0).text == "Kept\nThe story survives.")
        #expect(book.metadata.coverResource == "cover.png")
        #expect(try book.resource(named: "cover.png") == FB2Fixture.coverPNG)
        #expect(try book.resource(named: "huge.png") == huge)
    }

    @Test func markupOverItsOwnLimitIsRefusedWhateverTheBinaries() throws {
        // Parsing costs many times the markup's size; binaries cost the parser nothing.
        var limits = FB2Book.Limits()
        limits.maxMarkupBytes = 4_000
        let pictures = (1...20).map { FB2Fixture.binary(id: "p\($0).png", Data(repeating: UInt8($0), count: 3_000)) }.joined()
        let small = FB2Fixture.document(bodies: "<body><section><p>Short text.</p></section></body>", binaries: pictures)
        let book = try FB2Fixture.open(Data(small.utf8), limits: limits)
        #expect(try book.chapter(at: 0).text == "Short text.")
        #expect(try book.resource(named: "p20.png") == Data(repeating: 20, count: 3_000))
        // A long book of text alone is too large, not broken.
        let long = FB2Fixture.document(bodies: "<body><section>\(String(repeating: "<p>a</p>", count: 600))</section></body>")
        #expect(throws: BookImportError.tooLarge(limitBytes: 4_000)) {
            try FB2Fixture.open(Data(long.utf8), limits: limits)
        }
        #expect(throws: BookImportError.tooLarge(limitBytes: 4_000)) {
            try FB2Fixture.open(try FB2Fixture.zip([("long.fb2", Data(long.utf8))]), fileName: "long.fb2.zip", limits: limits)
        }
    }

    @Test func binariesAreCutOutByTheirMarkupOnly() {
        let markup = """
            <?xml version="1.0"?><!DOCTYPE FictionBook [<!ENTITY e "<binary id='dtd'>QUFB</binary>">]>\
            <FictionBook><!-- <binary id="comment">QUFB</binary> --><body><p title="a > b" class='x>'>\
            <![CDATA[<binary id="cdata">QUFB</binary>]]></p><binaryish id="other">x</binaryish></body>\
            <binary id="a&amp;b&#x21;" content-type="image/png">QUJD
            REVG</binary><fb:binary xmlns:fb="x" id='prefixed'>R0hJ</fb:binary ><binary id="empty"/>\
            <binary content-type="image/png">Tm9JZA==</binary></FictionBook><binary id="open">QUFB
            """
        let extracted = FB2Binaries.extract(from: Data(markup.utf8))
        #expect(extracted.binaries.map(\.id) == ["a&b!", "prefixed", "open"])
        #expect(extracted.binaries.map { String(decoding: $0.encoded, as: UTF8.self) } == ["QUJD\nREVG", "R0hJ", "QUFB"])
        let expected = """
            <?xml version="1.0"?><!DOCTYPE FictionBook [<!ENTITY e "<binary id='dtd'>QUFB</binary>">]>\
            <FictionBook><!-- <binary id="comment">QUFB</binary> --><body><p title="a > b" class='x>'>\
            <![CDATA[<binary id="cdata">QUFB</binary>]]></p><binaryish id="other">x</binaryish></body>\
            </FictionBook>
            """
        #expect(String(decoding: extracted.markup, as: UTF8.self) == expected)
    }

    @Test func undecodableBase64IsAnError() throws {
        let document = FB2Fixture.document(
            bodies: "<body><section><p><image l:href=\"#x\"/>Text.</p></section></body>",
            binaries: "<binary id=\"x\" content-type=\"image/png\">!!!!</binary>")
        let book = try FB2Fixture.open(document)
        #expect(throws: BookImportError.self) { try book.resource(named: "x") }
    }

    @Test func base64WithoutPaddingOrWithLineBreaksDecodes() {
        let data = Data("any carnal pleas".utf8)
        let encoded = data.base64EncodedString().replacingOccurrences(of: "=", with: "")
        let broken = String(encoded.prefix(7)) + "\r\n  " + String(encoded.dropFirst(7))
        #expect(FB2Book.decodeBase64(Data(broken.utf8)) == data)
    }

    /// Plain or zipped, a document over the limit is too large, not broken; the zipped one
    /// is not inflated.
    @Test func documentOverTheLimitIsTooLarge() throws {
        var limits = FB2Book.Limits()
        limits.maxDocumentBytes = 100
        let document = FB2Fixture.document(bodies: "<body><p>Text.</p></body>")
        #expect(throws: BookImportError.tooLarge(limitBytes: 100)) {
            try FB2Fixture.open(Data(document.utf8), limits: limits)
        }
        #expect(throws: BookImportError.tooLarge(limitBytes: 100)) {
            try FB2Fixture.open(try FB2Fixture.zip([("book.fb2", Data(document.utf8))]), fileName: "b.zip", limits: limits)
        }
        // The book is the largest entry: over the limit, the archive is too large, and a
        // smaller entry under it is not imported in its place.
        limits.maxDocumentBytes = document.utf8.count
        let longer = FB2Fixture.document(bodies: "<body><p>Text, and more of it.</p></body>")
        let both = try FB2Fixture.zip([("longer.fb2", Data(longer.utf8)), ("book.fb2", Data(document.utf8))])
        #expect(throws: BookImportError.tooLarge(limitBytes: document.utf8.count)) {
            try FB2Fixture.open(both, fileName: "b.zip", limits: limits)
        }
        limits.maxDocumentBytes = longer.utf8.count
        #expect(try FB2Fixture.open(both, fileName: "b.zip", limits: limits).chapter(at: 0).text == "Text, and more of it.")
    }

    @Test func deepNestingEnds() throws {
        let depth = 5_000
        let sections = String(repeating: "<section><title><p>Level</p></title>", count: depth) + "<p>Bottom.</p>"
            + String(repeating: "</section>", count: depth)
        let emphasis = String(repeating: "<emphasis><strong>", count: depth) + "deep"
            + String(repeating: "</strong></emphasis>", count: depth)
        let cites = String(repeating: "<cite><poem><stanza>", count: depth) + "<v>verse</v>"
            + String(repeating: "</stanza></poem></cite>", count: depth)
        // Titles and metadata are read with `LXNode.textContent`, which recurses.
        let title = "<section><title><p>\(emphasis)</p></title><p>Text.</p></section>"
        let wrappedTitle = "<section><title><p>A</p></title>\(title)\(title)</section>"
        let description = "<description><title-info><book-title>\(emphasis)</book-title></title-info></description>"
        let cases = [sections, "<section><p>\(emphasis)</p></section>", "<section>\(cites)</section>", title, wrappedTitle]
        for (index, body) in cases.enumerated() {
            let document = FB2Fixture.document(
                description: index == 0 ? description : FB2Fixture.description,
                bodies: "<body><section><p>Start.</p></section>\(body)</body>")
            do {
                let book = try FB2Fixture.open(document)
                for index in 0..<book.chapterCount { _ = try book.chapter(at: index) }
                _ = book.toc
            } catch is BookImportError {
                // Refusing is fine; crashing is not.
            }
        }
    }

    @Test func entityBombsAreNotExpanded() throws {
        var entities = "<!ENTITY lol0 \"lollollollollollollollollollol\">"
        for level in 1...9 {
            let previous = String(repeating: "&lol\(level - 1);", count: 10)
            entities += "<!ENTITY lol\(level) \"\(previous)\">"
        }
        let document = """
            <?xml version="1.0"?>
            <!DOCTYPE FictionBook [\(entities)]>
            <FictionBook><body><section><p>Start &lol0; &lol9; end.</p></section></body></FictionBook>
            """
        // libxml2 stops at the bomb; nothing is expanded either way.
        let text = try FB2Fixture.open(document).chapter(at: 0).text
        #expect(text.hasPrefix("Start lollollollollollollollollollol"))
        #expect(text.utf16.count < 100)
    }

    @Test func externalEntitiesAreNeverLoaded() throws {
        let document = """
            <?xml version="1.0"?>
            <!DOCTYPE FictionBook [<!ENTITY secret SYSTEM "file:///etc/hosts"><!ENTITY name "Vale">]>
            <FictionBook><body><section><p>Start &secret; &name; end.</p></section></body></FictionBook>
            """
        #expect(try FB2Fixture.open(document).chapter(at: 0).text == "Start Vale end.")
    }

    @Test func manyRepeatedEntitiesStayWithinTheBudget() throws {
        let value = String(repeating: "x", count: 4_000)
        let references = String(repeating: "&big;", count: 100)
        let document = """
            <?xml version="1.0"?>
            <!DOCTYPE FictionBook [<!ENTITY big "\(value)">]>
            <FictionBook><body><section><p>\(references)</p></section></body></FictionBook>
            """
        let text = try FB2Fixture.open(document).chapter(at: 0).text
        #expect(text.utf16.count <= FB2Converter.entityTextBudget)
    }

    @Test func mutatedAndTruncatedBooksThrowOrOpen() throws {
        let original = Data(FB2BookTests.document.utf8)
        var generator = SeededGenerator(seed: 0xFB2)
        for round in 0..<300 {
            var data = original
            if round % 3 == 0 {
                data = data.prefix(Int.random(in: 0..<data.count, using: &generator))
            } else {
                for _ in 0..<Int.random(in: 1...12, using: &generator) {
                    let index = Int.random(in: 0..<data.count, using: &generator)
                    switch Int.random(in: 0..<4, using: &generator) {
                    case 0: data[index] = UInt8.random(in: 0...255, using: &generator)
                    case 1: data[index] = [UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "&"), UInt8(ascii: "/")].randomElement(using: &generator)!
                    case 2: data.removeSubrange(index..<min(data.count, index + Int.random(in: 1...40, using: &generator)))
                    default: data.insert(contentsOf: data[index..<min(data.count, index + 30)], at: index)
                    }
                    if data.isEmpty { break }
                }
            }
            exercise(data)
        }
    }

    @Test func mutatedZippedBooksThrowOrOpen() throws {
        let original = try FB2Fixture.zip([("book.fb2", Data(FB2BookTests.document.utf8))])
        var generator = SeededGenerator(seed: 0x21F)
        for round in 0..<120 {
            var data = original
            if round % 4 == 0 {
                data = data.prefix(Int.random(in: 0..<data.count, using: &generator))
            } else {
                for _ in 0..<Int.random(in: 1...6, using: &generator) {
                    data[Int.random(in: 0..<data.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
                }
            }
            exercise(data, fileName: "book.fb2.zip")
        }
    }

    private func exercise(_ data: Data, fileName: String = "book.fb2") {
        do {
            let book = try FB2Fixture.open(data, fileName: fileName)
            for index in 0..<book.chapterCount {
                let chapter = try book.chapter(at: index)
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
