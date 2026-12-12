import CoreModel
import Foundation
import ListeningShared
import Testing
@testable import BookLibrary

/// The two sample books the app adds at a fresh install (decision 116), as committed in
/// `NovelHere/SampleBooks` and built by `scripts/samples/make_sample_books.py` from
/// `scripts/samples/source`: each imports as an EPUB with its title, author and language, a
/// title page that credits the author (and the translator) and that listening passes over,
/// and one chapter per source chapter, named in the contents, whose text is the source's
/// word for word.
@Suite struct BundledSampleBooksTests {
    struct Sample: Sendable, CustomStringConvertible {
        var file: String
        var source: String
        var title: String
        var author: String
        var language: String
        /// What the title page must say besides the title.
        var credits: [String]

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
    ]

    /// <repository>/NovelHereCore/Tests/BookLibraryTests/<this file>.
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The source's chapters: a "# " line names one, every other non-empty line is a
    /// paragraph (as the script reads it).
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
                chapters[chapters.count - 1].paragraphs.append(line)
            }
        }
        return chapters
    }

    /// A chapter's text as lines, without the empty ones.
    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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
        for (offset, chapter) in chapters.enumerated() {
            let shown = try await fixture.library.displayChapter(bookID: book.id, index: offset + 1)
            #expect(shown.title == chapter.title)
            #expect(Self.lines(shown.text) == [chapter.title] + chapter.paragraphs)
        }
    }
}
