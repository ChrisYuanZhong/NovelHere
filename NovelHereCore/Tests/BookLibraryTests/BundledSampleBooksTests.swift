import CoreModel
import Foundation
import ListeningShared
import Testing
@testable import BookLibrary

/// The books the app adds at a fresh install, the two public-domain sample books (decision
/// 116) and the tutorials (decision 122), as committed in `NovelHere/SampleBooks` and built
/// by `scripts/samples/make_sample_books.py` from `scripts/samples/source`: each imports as an
/// EPUB with its title, author and language, a title page that credits the author (and the
/// translator) and is front matter, and one chapter per source chapter, named in the
/// contents, whose text is the source's word for word (a tutorial's without its markup). A
/// tutorial's rights line closes its last chapter: no title page holds a copyright notice,
/// because listening reads the title page first unless Skip Front Matter is on. Every bundled
/// book is listed here, and no two share a title and an author, so a fresh install never asks
/// whether one replaces another.
@Suite struct BundledSampleBooksTests {
    struct Sample: Sendable, CustomStringConvertible {
        var file: String
        var source: String
        var title: String
        var author: String
        var language: String
        /// What the title page must say besides the title.
        var credits: [String]
        /// The lines after the last chapter's text.
        var closing: [String] = []

        var description: String { file }
    }

    static let samples = [
        Sample(
            file: "AesopsFables.epub", source: "aesops-fables.txt", title: "Aesop's Fables", author: "Aesop",
            language: "en",
            credits: ["Aesop", "Translated from the Greek by George Fyler Townsend", "George Routledge and Sons, 1867"]),
        Sample(
            file: "ZhuZiqingEssays.epub", source: "zhu-ziqing-essays.txt", title: "朱自清散文两篇", author: "朱自清",
            language: "zh-CN", credits: ["朱自清", "《踪迹》（上海亚东图书馆，1924 年）"]),
        Sample(
            file: "NovelHereTutorial.epub", source: "tutorial-en.txt", title: "Tutorial", author: "NovelHere",
            language: "en", credits: ["NovelHere"], closing: ["© 2026 Chris Zhong. All rights reserved."]),
        Sample(
            file: "NovelHereTutorial-zh-Hans.epub", source: "tutorial-zh-hans.txt", title: "使用指南", author: "NovelHere",
            language: "zh-CN", credits: ["NovelHere"], closing: ["© 2026 Chris Zhong。保留所有权利。"]),
    ]

    /// <repository>/NovelHereCore/Tests/BookLibraryTests/<this file>.
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The source's chapters: a "# " line names one, every other non-empty line is a
    /// paragraph (as the script reads it), as shown: a tutorial's markup ([[a NovelHere
    /// label]] and {{an Apple label}}, in bold, and <<a Siri phrase>>) without its brackets.
    static func chapters(of sample: Sample) throws -> [(title: String, paragraphs: [String])] {
        let text = try String(
            contentsOf: repository.appendingPathComponent("scripts/samples/source").appendingPathComponent(sample.source),
            encoding: .utf8)
        var chapters: [(title: String, paragraphs: [String])] = []
        for line in text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) })
        where !line.isEmpty {
            if line.hasPrefix("# ") {
                chapters.append((String(line.dropFirst(2)), []))
            } else {
                chapters[chapters.count - 1].paragraphs.append(shown(line))
            }
        }
        return chapters
    }

    /// A source paragraph's text as the book shows it: the script turns each mark into its
    /// text (and refuses a stray bracket).
    static func shown(_ paragraph: String) -> String {
        ["[[", "]]", "{{", "}}", "<<", ">>"].reduce(paragraph) { $0.replacingOccurrences(of: $1, with: "") }
    }

    /// A chapter's text as lines, without the empty ones.
    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    @Test func everyBundledBookIsListed() throws {
        let folder = Self.repository.appendingPathComponent("NovelHere/SampleBooks")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".epub") }
        #expect(Set(files) == Set(Self.samples.map(\.file)))
        #expect(Set(Self.samples.map(\.file)).count == Self.samples.count)
    }

    /// Two bundled books with the same title and author would make a fresh install ask
    /// whether the newer replaces the earlier (`NovelHereServices.earlierVersion(of:)`);
    /// `importsAsWritten` checks each book's title and author.
    @Test func noTwoShareATitleAndAnAuthor() {
        let books = Self.samples.map { [$0.title, $0.author] }
        #expect(Set(books).count == books.count)
    }

    @Test(arguments: samples)
    func importsAsWritten(_ sample: Sample) async throws {
        let fixture = try LibraryFixture()
        let url = Self.repository.appendingPathComponent("NovelHere/SampleBooks").appendingPathComponent(sample.file)
        let book = try await fixture.importNew(url)
        #expect(book.format == .epub)
        #expect(book.metadata.title == sample.title)
        #expect(book.metadata.author == sample.author)
        #expect(book.metadata.language == sample.language)

        let chapters = try Self.chapters(of: sample)
        #expect(chapters.count >= 2)
        // The title page, then the chapters; the contents list names the chapters only.
        #expect(book.chapterCount == chapters.count + 1)
        #expect(book.toc.map(\.title) == chapters.map(\.title))
        #expect(book.toc.map(\.chapterIndex) == Array(1...chapters.count))
        #expect(book.toc.allSatisfy { $0.level == 0 && $0.utf16Offset == 0 })

        let outline = try await fixture.library.outline(bookID: book.id)
        #expect(outline.chapters.map(\.isFrontMatter) == [true] + Array(repeating: false, count: chapters.count))
        #expect(outline.firstChapterToListen(skippingFrontMatter: true) == 1)

        let titlePage = Self.lines(try await fixture.library.displayChapter(bookID: book.id, index: 0).text)
        #expect(titlePage.first == sample.title)
        for credit in sample.credits {
            #expect(titlePage.contains { $0.contains(credit) }, "\(credit)")
        }
        #expect(!titlePage.contains { $0.contains("©") })
        for (offset, chapter) in chapters.enumerated() {
            let shown = try await fixture.library.displayChapter(bookID: book.id, index: offset + 1)
            #expect(shown.title == chapter.title)
            let closing = offset == chapters.count - 1 ? sample.closing : []
            #expect(Self.lines(shown.text) == [chapter.title] + chapter.paragraphs + closing)
        }
    }
}
