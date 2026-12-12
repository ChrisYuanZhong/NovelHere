import CoreModel
import Darwin
import EPUBImport
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import BookLibrary

/// Where the owner's test EPUB is on this machine. The book is copyrighted and is never
/// part of the repository, and neither is its location: the path comes from the environment
/// variable `NOVELHERE_TEST_EPUB`, or else from the key "testEPUB" in the gitignored file
/// `TestFixtures/paths.local.json` at the repository root. With neither, or when the file
/// is not readable, the tests that need the book are skipped.
enum LocalTestBook {
    static let path: String? = {
        if let value = ProcessInfo.processInfo.environment["NOVELHERE_TEST_EPUB"], !value.isEmpty {
            return NSString(string: value).expandingTildeInPath
        }
        // <repository>/NovelHereCore/Tests/<target>/<this file>
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = repository.appendingPathComponent("TestFixtures/paths.local.json")
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["testEPUB"] as? String, !value.isEmpty
        else { return nil }
        return NSString(string: value).expandingTildeInPath
    }()

    static var isAvailable: Bool {
        path.map { FileManager.default.isReadableFile(atPath: $0) } ?? false
    }

    static var url: URL { URL(fileURLWithPath: path ?? "") }
}

/// The process's peak resident memory so far (`ru_maxrss`, bytes on Darwin).
func peakResidentBytes() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return usage.ru_maxrss
}

/// M1 "done when": the test book imports with its nested TOC and front matter flagged.
/// Only chapter titles of the book appear here.
@Suite(.serialized) struct RealBookTests {
    @Test(.enabled(if: LocalTestBook.isAvailable))
    func importsTheTestBook() async throws {
        let fixture = try LibraryFixture()
        let peakBefore = peakResidentBytes()
        let clock = ContinuousClock()
        let start = clock.now
        let book = try await fixture.importNew(LocalTestBook.url)
        let importTime = clock.now - start
        let peakAfter = peakResidentBytes()

        #expect(book.format == .epub)
        #expect(book.metadata.title == "天才俱乐部")
        #expect(book.chapterCount == 576)

        // Nested TOC: volumes above chapters.
        let volume = try #require(book.toc.first { $0.title == "第一卷 《黄雀》" })
        let chapter33 = try #require(book.toc.first { $0.title == "第33章 坦白" })
        #expect(volume.level < chapter33.level)

        // Front matter: the cover and the maker's notes, not the story.
        let outline = try await fixture.library.outline(bookID: book.id)
        #expect(outline.chapters[0].title == "封面")
        #expect(outline.chapters[0].isFrontMatter)
        #expect(try #require(outline.chapters.first { $0.title == "制作说明" }).isFrontMatter)
        #expect(!outline.chapters[chapter33.chapterIndex].isFrontMatter)
        #expect(outline.chapters.filter(\.isFrontMatter).count < 10)

        // The cover is stored.
        let cover = try #require(fixture.library.coverImageURL(bookID: book.id))
        #expect(try Data(contentsOf: cover).prefix(2) == Data([0xFF, 0xD8]))

        // Every chapter is EPUBImport's output, and the listening layer gets its sentences.
        let reference = try EPUBBook(url: LocalTestBook.url)
        let serveStart = clock.now
        var sentences = 0
        for index in 0..<book.chapterCount {
            let expected = try reference.chapter(at: index)
            #expect(try await fixture.library.displayChapter(bookID: book.id, index: index) == expected)
            let prepared = try await fixture.library.chapter(bookID: book.id, index: index)
            #expect(prepared.text == expected.text)
            sentences += prepared.sentences.count
        }
        let serveTime = clock.now - serveStart
        let textBytes = try FileManager.default.attributesOfItem(
            atPath: fixture.directory(of: book.id).appendingPathComponent("text.utf8").path)[.size] as? Int ?? 0
        let cache = await fixture.library.preparedChapters

        print("""
            [RealBook import] time: \(importTime), process peak RSS before: \(peakBefore >> 20) MB, \
            after: \(peakAfter >> 20) MB, text.utf8: \(textBytes >> 10) KB, toc entries: \(book.toc.count), \
            front matter: \(outline.chapters.filter(\.isFrontMatter).map(\.index)); \
            serving 576 chapters twice (display + prepared): \(serveTime), sentences: \(sentences), \
            prepared cache: \(cache.count) chapters, \(cache.totalCost >> 10) KB
            """)
    }
}
