import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TXTImport
@testable import BookLibrary

@Suite struct TXTImportingTests {
    struct EncodedSample: Sendable, CustomTestStringConvertible {
        var name: String
        var bytes: @Sendable () throws -> Data
        var text: String
        var ianaName: String

        var testDescription: String { name }
    }

    static let samples: [EncodedSample] = [
        EncodedSample(name: "UTF-8", bytes: { try SampleText.data(SampleText.simplified, .utf8) },
                      text: SampleText.simplified, ianaName: "utf-8"),
        EncodedSample(name: "UTF-8 with BOM", bytes: { Data([0xEF, 0xBB, 0xBF]) + (try SampleText.data(SampleText.simplified, .utf8)) },
                      text: SampleText.simplified, ianaName: "utf-8"),
        EncodedSample(name: "GB18030", bytes: { try SampleText.data(SampleText.simplified, SampleText.gb18030) },
                      text: SampleText.simplified, ianaName: "gb18030"),
        EncodedSample(name: "Big5", bytes: { try SampleText.data(SampleText.traditional, SampleText.plainBig5) },
                      text: SampleText.traditional, ianaName: "big5-hkscs"),
        EncodedSample(name: "UTF-16LE with BOM",
                      bytes: { Data([0xFF, 0xFE]) + (try SampleText.data(SampleText.simplified, .utf16LittleEndian)) },
                      text: SampleText.simplified, ianaName: "utf-16le"),
        EncodedSample(name: "UTF-16BE with BOM",
                      bytes: { Data([0xFE, 0xFF]) + (try SampleText.data(SampleText.simplified, .utf16BigEndian)) },
                      text: SampleText.simplified, ianaName: "utf-16be"),
        EncodedSample(name: "UTF-16LE without BOM", bytes: { try SampleText.data(SampleText.simplified, .utf16LittleEndian) },
                      text: SampleText.simplified, ianaName: "utf-16le"),
        EncodedSample(name: "UTF-16BE without BOM", bytes: { try SampleText.data(SampleText.simplified, .utf16BigEndian) },
                      text: SampleText.simplified, ianaName: "utf-16be"),
    ]

    @Test(arguments: samples)
    func importsEveryEncodingAsTheSameChapters(_ sample: EncodedSample) async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try sample.bytes(), named: "山路.txt")
        let book = try await fixture.importNew(url)

        #expect(book.format == .txt)
        #expect(book.sourceEncoding == sample.ianaName)
        #expect(book.metadata.title == "山路")
        #expect(book.sourceFileName == "source.txt")
        #expect(book.importedAt == LibraryFixture.start)

        // What is served is what TXTImport makes of the same text in UTF-8.
        let reference = try TXTBook(url: try fixture.write(try SampleText.data(sample.text, .utf8), named: "reference.txt"))
        #expect(book.chapterCount == reference.chapterCount)
        #expect(book.toc == reference.toc)
        for index in 0..<reference.chapterCount {
            #expect(try await fixture.library.displayChapter(bookID: book.id, index: index) == reference.chapter(at: index))
        }
        #expect(try fixture.database.books.books() == [book])
    }

    @Test func theTitlePageIsFrontMatterAndTheChaptersAreNot() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        let outline = try await fixture.library.outline(bookID: book.id)
        #expect(outline.chapters.map(\.isFrontMatter) == [true, false, false])
        #expect(outline.chapters.map(\.title) == ["", "第一章 归乡", "第二章 旧屋"])
        #expect(book.metadata.author == "林间客")
    }

    /// A TXT book declares no language: the one its text is in is stored, so the on-device
    /// voice matches it. Chinese takes the tags of the system's Mandarin voices.
    @Test func theLanguageIsToldFromTheText() async throws {
        let fixture = try LibraryFixture()
        func language(of text: String, named name: String) async throws -> String? {
            try await fixture.importNew(try fixture.write(try SampleText.data(text, .utf8), named: name)).metadata.language
        }
        #expect(try await language(of: SampleText.simplified, named: "s.txt") == "zh-CN")
        #expect(try await language(of: SampleText.traditional, named: "t.txt") == "zh-TW")
        let english = """
            Chapter 1

            It was a bright cold day in April, and the clocks were striking thirteen. Winston Smith, his chin
            nuzzled into his breast in an effort to escape the vile wind, slipped quickly through the glass doors.
            """
        #expect(try await language(of: english, named: "e.txt") == "en")
        // Nothing to tell a language by: none is stored.
        #expect(try await language(of: "12345 67890 !!! ???", named: "n.txt") == nil)
    }

    /// A book that declares a language keeps it, whatever its text is in.
    @Test func aDeclaredLanguageIsKept() {
        #expect(!LanguageDetection.isUndeclared("en"))
        #expect(LanguageDetection.isUndeclared(nil))
        #expect(LanguageDetection.isUndeclared(" "))
        #expect(LanguageDetection.isUndeclared("UND"))
        var sample = LanguageSample()
        sample.add(ChapterContent(title: "", text: "Copyright © 2020. All rights reserved.", isFrontMatter: true))
        sample.add(ChapterContent(title: "", text: "夜色深沉，少年站在山巅之上。\u{FFFC}"))
        #expect(sample.text == "夜色深沉，少年站在山巅之上。")
    }

    @Test func theOptionsReachTheConversion() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SampleText.data(SampleText.traditional, SampleText.plainBig5), named: "b.txt")
        // A manual encoding is honored even when wrong; a rule list without a match gives
        // one chapter; the title replaces the file name.
        let noHeadings = [ChapterRule(id: "none", name: "none", pattern: "^NO HEADING HERE$")]
        let book = try await fixture.importNew(url, options: BookImportOptions(
            txtEncoding: SampleText.gb18030, title: "改过的书名", chapterRules: noHeadings))
        #expect(book.sourceEncoding == "gb18030")
        #expect(book.metadata.title == "改过的书名")
        #expect(book.chapterCount == 1)
        let text = try await fixture.library.displayChapter(bookID: book.id, index: 0).text
        #expect(!text.contains("母親"))
    }

    /// PLAN 4.2: the app offers another encoding when the one used was guessed or bytes
    /// were lost; the import says which.
    @Test func theImportSaysHowTheTextWasDecoded() async throws {
        let fixture = try LibraryFixture()
        func decoding(of data: Data, named name: String, options: BookImportOptions = BookImportOptions()) async throws -> TXTDecoding? {
            let result = try await fixture.library.importBook(from: try fixture.write(data, named: name), options: options)
            guard case .imported(_, let decoding) = result else {
                Issue.record("expected a new book, got \(result)")
                return nil
            }
            return decoding
        }
        // Valid UTF-8 is proven, not guessed.
        #expect(try await decoding(of: SampleText.data(SampleText.simplified, .utf8), named: "a.txt")
            == TXTDecoding(detection: TXTEncodingDetection(encoding: .utf8, source: .validUTF8), hadInvalidBytes: false))
        // GB18030 is told from Big5 by Foundation's detector: a guess.
        let gb18030 = try SampleText.data(SampleText.simplified, SampleText.gb18030)
        #expect(try await decoding(of: gb18030, named: "b.txt")
            == TXTDecoding(detection: TXTEncodingDetection(encoding: SampleText.gb18030, source: .heuristic), hadInvalidBytes: false))
        // A byte that is no GB18030 becomes U+FFFD.
        var damaged = gb18030
        damaged.insert(0xFF, at: damaged.count / 2)
        let lost = try await decoding(of: damaged, named: "c.txt")
        #expect(lost?.detection.isGuess == true)
        #expect(lost?.hadInvalidBytes == true)
        // The user's pick is no guess, even when it loses bytes.
        #expect(try await decoding(
            of: SampleText.data(SampleText.traditional, SampleText.plainBig5), named: "d.txt",
            options: BookImportOptions(txtEncoding: .utf8))
            == TXTDecoding(detection: TXTEncodingDetection(encoding: .utf8, source: .manual), hadInvalidBytes: true))
        // An EPUB has none.
        let epub = try await fixture.library.importBook(from: try fixture.write(try SampleEPUB.builder().archiveData(), named: "e.epub"))
        #expect(epub == .imported(epub.book, txtDecoding: nil))
    }

    @Test func theEncodingNamesRoundTrip() throws {
        for encoding in TXTEncoding.manualChoices {
            let name = try #require(TextEncodings.ianaName(of: encoding))
            #expect(TextEncodings.encoding(ianaName: name) == encoding)
        }
        #expect(TextEncodings.encoding(ianaName: "no-such-charset") == nil)
    }

    @Test func theSourceIsKeptAsItWas() async throws {
        let fixture = try LibraryFixture()
        let bytes = try SampleText.data(SampleText.simplified, SampleText.gb18030)
        let book = try await fixture.importNew(try fixture.write(bytes, named: "b.txt"))
        let directory = fixture.directory(of: book.id)
        #expect(try Data(contentsOf: directory.appendingPathComponent("source.txt")) == bytes)
        let hash = try String(contentsOf: directory.appendingPathComponent("source.sha256"), encoding: .utf8)
        #expect(hash == StableHash.sha256Hex(bytes))
        // The text file is every chapter back to back.
        let text = try Data(contentsOf: directory.appendingPathComponent("text.utf8"))
        let chapters = try fixture.database.books.chapters(bookID: book.id)
        #expect(chapters.last?.textByteRange.upperBound == text.count)
        #expect(fixture.library.coverImageURL(bookID: book.id) == nil)
    }

    @Test func theKeptSourceIsNamedForTheApp() async throws {
        let fixture = try LibraryFixture()
        let bytes = try SampleText.data(SampleText.simplified, SampleText.gb18030)
        let book = try await fixture.importNew(try fixture.write(bytes, named: "b.txt"))
        let source = try #require(fixture.library.sourceFileURL(of: book))
        #expect(source == fixture.directory(of: book.id).appendingPathComponent("source.txt"))
        #expect(try Data(contentsOf: source) == bytes)
        // Names that are no file of the library reach nothing outside it.
        var outside = book
        outside.sourceFileName = "../b.txt"
        #expect(fixture.library.sourceFileURL(of: outside) == nil)
        outside = book
        outside.id = ".."
        #expect(fixture.library.sourceFileURL(of: outside) == nil)
        // A book whose file is gone has none.
        try FileManager.default.removeItem(at: source)
        #expect(fixture.library.sourceFileURL(of: book) == nil)
    }
}
