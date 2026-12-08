import CoreModel
import EPUBImport
import Foundation
import Testing
@testable import FB2Import

@Suite struct FB2DetectionAndEncodingTests {
    /// Letters every Cyrillic encoding has (KOI8-R lacks the typographic quotes and dashes).
    static let story = "Пароход пришёл на рассвете. Никто не ждал, сказала она."

    static func russianDocument(encoding: String) -> String {
        FB2Fixture.document(
            description: """
                <description><title-info><author><first-name>Анна</first-name><last-name>Роу</last-name></author>
                <book-title>Дорога к гавани</book-title><lang>ru</lang></title-info></description>
                """,
            bodies: "<body><section><title><p>Глава первая</p></title><p>\(story)</p></section></body>",
            encoding: encoding)
    }

    @Test(arguments: [
        ("windows-1251", String.Encoding.windowsCP1251),
        ("UTF-8", String.Encoding.utf8),
        ("koi8-r", TextEncodings.encoding(.KOI8_R)),
    ])
    func declaredEncodingsAreDecoded(name: String, encoding: String.Encoding) throws {
        let data = try #require(Self.russianDocument(encoding: name).data(using: encoding))
        let book = try FB2Fixture.open(data)
        #expect(book.metadata.title == "Дорога к гавани")
        #expect(book.metadata.author == "Анна Роу")
        #expect(try book.chapter(at: 0).text == "Глава первая\n\(Self.story)")
    }

    @Test func undefinedByteInWindows1251LosesOnlyThatByte() throws {
        var data = try #require(Self.russianDocument(encoding: "windows-1251").data(using: .windowsCP1251))
        // 0x98 is the one byte windows-1251 leaves undefined: put it in the middle of the story.
        let storyBytes = try #require(Self.story.data(using: .windowsCP1251))
        let start = try #require(data.range(of: storyBytes)).lowerBound
        data[start + 8] = 0x98
        let text = try FB2Fixture.open(data).chapter(at: 0).text
        #expect(text.hasPrefix("Глава первая\nПароход"))
        #expect(text.hasSuffix("сказала она."))
    }

    @Test func damagedUTF8IsRepairedNotTruncated() throws {
        var data = Data(Self.russianDocument(encoding: "utf-8").utf8)
        let start = try #require(data.range(of: Data(Self.story.utf8))).lowerBound
        data[start + 3] = 0xFF
        let text = try FB2Fixture.open(data).chapter(at: 0).text
        #expect(text.contains("\u{FFFD}"))
        #expect(text.hasSuffix("сказала она."))
    }

    /// A stale label does not make a UTF-8 file unreadable: a UTF-8 byte-order mark wins over
    /// it, and UTF-8 bytes labeled UTF-16 are read as UTF-8.
    @Test func utf8UnderAStaleLabelIsReadAsUTF8() throws {
        let saved = Data([0xEF, 0xBB, 0xBF]) + Data(Self.russianDocument(encoding: "windows-1251").utf8)
        let labeled16 = Data(Self.russianDocument(encoding: "utf-16").utf8)
        for data in [saved, labeled16] {
            let book = try FB2Fixture.open(data)
            #expect(book.metadata.title == "Дорога к гавани")
            #expect(try book.chapter(at: 0).text == "Глава первая\n\(Self.story)")
        }
    }

    @Test func utf16WithByteOrderMarkIsRead() throws {
        let document = Self.russianDocument(encoding: "UTF-16")
        let data = try #require(document.data(using: .utf16LittleEndian))
        let book = try FB2Fixture.open(Data([0xFF, 0xFE]) + data)
        #expect(book.metadata.title == "Дорога к гавани")
        #expect(FB2Book.matches(head: Data([0xFF, 0xFE]) + data))
    }

    @Test(arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian])
    func utf16KeepsNamedEntities(encoding: String.Encoding) throws {
        // HTML entity names are declared for the parser only in an ASCII-compatible document.
        let document = FB2Fixture.document(
            bodies: "<body><section><p>He said &laquo;yes&raquo; &mdash; twice.</p></section></body>", encoding: "UTF-16")
        let bom: [UInt8] = encoding == .utf16LittleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]
        let unmarked = try #require(document.data(using: encoding))
        #expect(try FB2Fixture.open(Data(bom) + unmarked).chapter(at: 0).text == "He said «yes» — twice.")
        // Without a byte-order mark it is told by its zero bytes, and declared UTF-8 once converted.
        let converted = String(decoding: FB2Encoding.utf8Document(unmarked), as: UTF8.self)
        #expect(converted.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        #expect(converted.contains("&laquo;yes&raquo;"))
        // And such a file is recognized and imported.
        #expect(FB2Book.matches(head: unmarked))
        #expect(try FB2Fixture.open(unmarked).chapter(at: 0).text == "He said «yes» — twice.")
    }

    @Test func headIsRecognizedPastTheProlog() {
        let heads = [
            "<FictionBook>",
            "\u{FEFF}<?xml version=\"1.0\"?>\n<!-- made by hand -->\n<fb:FictionBook xmlns:fb=\"x\">",
            "<?xml version='1.0' encoding='windows-1251'?><!DOCTYPE FictionBook [<!ENTITY a \"<b>\">]><FictionBook/>",
            "  \r\n<?xml-stylesheet href=\"a.css\"?><FictionBook\n xmlns=\"http://www.gribuser.ru/xml/fictionbook/2.0\">",
        ]
        for head in heads {
            #expect(FB2Book.matches(head: Data(head.utf8)), "\(head)")
        }
        let others = [
            "", "<", "<?xml version=\"1.0\"?>", "<html><body>FictionBook</body></html>", "FictionBook",
            "<!-- <FictionBook> -->", "<?xml version=\"1.0\"?><package/>", "PK\u{03}\u{04}",
            "<!-- never closed <FictionBook>",
        ]
        for head in others {
            #expect(!FB2Book.matches(head: Data(head.utf8)), "\(head)")
        }
    }

    @Test func zippedBookIsReadFromItsLargestFB2Entry() throws {
        let small = FB2Fixture.document(bodies: "<body><section><p>Short draft.</p></section></body>")
        let large = FB2Fixture.document(
            bodies: "<body><section><p>The finished book, which is longer than the draft.</p></section></body>")
        let archive = try FB2Fixture.zip([
            ("readme.txt", Data("not a book".utf8)),
            ("__MACOSX/._book.fb2", Data("resource fork".utf8)),
            ("a/draft.fb2", Data(small.utf8)),
            ("book.FB2", Data(large.utf8)),
        ])
        let url = FB2Fixture.temporaryURL("book.fb2.zip")
        try archive.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(FB2Book.matches(archive: try EPUBArchive(url: url)))
        let book = try FB2Book(url: url)
        #expect(try book.chapter(at: 0).text == "The finished book, which is longer than the draft.")
        #expect(book.metadata.title == "The Harbor Road")
    }

    @Test func zippedBookWithoutTitleIsNamedAfterTheFile() throws {
        let document = FB2Fixture.document(description: "<description/>", bodies: "<body><p>Text.</p></body>")
        let archive = try FB2Fixture.zip([("x.fb2", Data(document.utf8))])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-fb2-\(UUID().uuidString)")
            .appendingPathComponent("Harbor.fb2.zip")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try archive.write(to: url)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try FB2Book(url: url).metadata.title == "Harbor")
    }

    @Test func otherArchivesAreNotZippedFB2() throws {
        let cases: [[(name: String, data: Data)]] = [
            [("readme.txt", Data("text".utf8))],
            [("META-INF/container.xml", Data("<container/>".utf8)), ("OEBPS/book.fb2", Data("<FictionBook/>".utf8))],
            [("[Content_Types].xml", Data("<Types/>".utf8)), ("word/book.fb2", Data("<FictionBook/>".utf8))],
            [("__MACOSX/._book.fb2", Data("fork".utf8))],
        ]
        for entries in cases {
            let url = FB2Fixture.temporaryURL("other.zip")
            try FB2Fixture.zip(entries).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(!FB2Book.matches(archive: try EPUBArchive(url: url)))
        }
        // A .fb2 entry that holds no FB2.
        #expect(throws: BookImportError.unsupportedFormat) {
            try FB2Fixture.open(try FB2Fixture.zip([("book.fb2", Data("plain text".utf8))]), fileName: "book.fb2.zip")
        }
        #expect(throws: BookImportError.unsupportedFormat) {
            try FB2Fixture.open(try FB2Fixture.zip([("book.txt", Data("plain text".utf8))]), fileName: "book.zip")
        }
    }

    @Test func filesThatAreNoFB2AreRefused() {
        #expect(throws: BookImportError.unsupportedFormat) { try FB2Fixture.open(Data()) }
        #expect(throws: BookImportError.unsupportedFormat) { try FB2Fixture.open("Just some text.") }
        #expect(throws: BookImportError.unsupportedFormat) { try FB2Fixture.open("<html><body><p>Hi</p></body></html>") }
        #expect(throws: BookImportError.unreadable) {
            try FB2Book(url: FB2Fixture.temporaryURL("missing.fb2"))
        }
    }
}
