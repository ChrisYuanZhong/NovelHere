import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// Runs against the owner's test book when it is present on this machine (`LocalTestBook`
/// says where). The book is never copied into the repository; only chapter titles appear here.
@Suite struct RealBookTests {
    static var isAvailable: Bool { LocalTestBook.isAvailable }

    @Test(.enabled(if: RealBookTests.isAvailable))
    func opensAndParsesEveryChapter() throws {
        let clock = ContinuousClock()
        var opened: EPUBBook?
        let openTime = try clock.measure {
            opened = try EPUBBook(url: LocalTestBook.url)
        }
        let book = try #require(opened)

        #expect(book.metadata.title == "天才俱乐部")
        #expect(book.metadata.author == "城城与蝉")
        #expect(book.metadata.language == "zh-CN")
        #expect(book.chapterCount == 576)
        #expect(!book.isFixedLayout)

        // Nested TOC: volumes above chapters.
        let toc = book.toc
        let volume = try #require(toc.first { $0.title == "第一卷 《黄雀》" })
        let chapter33 = try #require(toc.first { $0.title == "第33章 坦白" })
        #expect(volume.level < chapter33.level)
        #expect(toc.count >= 576)
        #expect(toc.allSatisfy { (0..<576).contains($0.chapterIndex) })
        #expect(zip(toc, toc.dropFirst()).allSatisfy { $0.position <= $1.position })

        // Every chapter parses.
        var chapters: [ChapterContent] = []
        let parseTime = try clock.measure {
            chapters = try (0..<book.chapterCount).map { try book.chapter(at: $0) }
        }
        let characters = chapters.reduce(0) { $0 + $1.text.count }
        let utf16Units = chapters.reduce(0) { $0 + $1.text.utf16.count }
        #expect((2_600_000...3_000_000).contains(characters))
        #expect(chapters.allSatisfy { TextNormalizer.isNormalized($0.text) })
        #expect(chapters.allSatisfy { !$0.title.isEmpty })

        // Offsets stay inside the text and placeholders sit where attachments say.
        for chapter in chapters {
            let units = Array(chapter.text.utf16)
            for run in chapter.styleRuns {
                #expect(run.range.lowerBound >= 0 && run.range.upperBound <= units.count && !run.range.isEmpty)
            }
            #expect(chapter.attachments.count == units.count(where: { $0 == 0xFFFC }))
            for attachment in chapter.attachments {
                #expect(units.indices.contains(attachment.utf16Offset) && units[attachment.utf16Offset] == 0xFFFC)
            }
        }

        // Front matter: the cover and the maker's notes, and not the story.
        let cover = try #require(chapters.first)
        #expect(cover.title == "封面")
        #expect(cover.isFrontMatter)
        let notes = try #require(chapters.first { $0.title == "制作说明" })
        #expect(notes.isFrontMatter)
        let frontMatter = chapters.indices.filter { chapters[$0].isFrontMatter }
        #expect(frontMatter.count < 10)
        let chapter33Content = chapters[chapter33.chapterIndex]
        #expect(chapter33Content.title == "第33章 坦白")
        #expect(!chapter33Content.isFrontMatter)

        // Images: the cover and every attachment resolve to non-empty bytes.
        let coverData = try book.resource(named: try #require(book.metadata.coverResource))
        #expect(coverData.prefix(2) == Data([0xFF, 0xD8]))
        #expect(cover.attachments.map(\.resourceName) == [book.metadata.coverResource])
        let resources = Set(chapters.flatMap { $0.attachments.map(\.resourceName) })
        #expect(!resources.isEmpty)
        var sawWebP = false
        for name in resources {
            let data = try book.resource(named: name)
            #expect(!data.isEmpty)
            if data.count > 12, data.prefix(4) == Data("RIFF".utf8), data.dropFirst(8).prefix(4) == Data("WEBP".utf8) {
                sawWebP = true
            }
        }
        #expect(sawWebP)

        print("""
            [RealBook] open: \(openTime), parse 576 chapters: \(parseTime), \
            characters: \(characters), utf16: \(utf16Units), toc entries: \(toc.count), \
            max toc level: \(toc.map(\.level).max() ?? 0), front matter indices: \(frontMatter), \
            attachments: \(chapters.reduce(0) { $0 + $1.attachments.count }) (\(resources.count) distinct), \
            style runs: \(chapters.reduce(0) { $0 + $1.styleRuns.count })
            """)
    }

    @Test(.enabled(if: RealBookTests.isAvailable))
    func parsesChaptersInParallel() async throws {
        let book = try EPUBBook(url: LocalTestBook.url)
        let clock = ContinuousClock()
        let start = clock.now
        let total = try await withThrowingTaskGroup(of: Int.self) { group in
            for index in 0..<book.chapterCount {
                group.addTask { try book.chapter(at: index).text.utf16.count }
            }
            return try await group.reduce(0, +)
        }
        print("[RealBook] parallel parse of \(book.chapterCount) chapters: \(clock.now - start), utf16: \(total)")
        #expect(total > 2_600_000)
    }
}
