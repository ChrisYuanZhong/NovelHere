import CoreModel
import Foundation
import ImageIO
import Testing
@testable import MOBIImport

/// Runs against the owner's MOBI and AZW3 books when they are on this machine
/// (`LocalMOBIBooks` says where). The books are never copied into the repository, and no
/// text of theirs appears here. Serialized, so the timings printed are each book's alone.
@Suite(.serialized) struct RealMOBIBookTests {
    @Test(.enabled(if: LocalMOBIBooks.isAvailable), arguments: LocalMOBIBooks.paths)
    func opensAndConvertsEveryChapter(path: String) throws {
        let url = URL(fileURLWithPath: path)
        // The owner's books live in iCloud Drive, whose first read of a file may download
        // it: read it once, so the timings are the reader's own.
        _ = try Data(contentsOf: url)
        let clock = ContinuousClock()
        var opened: MOBIBook?
        let openTime = try clock.measure { opened = try MOBIBook(url: url) }
        let book = try #require(opened)

        // Metadata: a title always; an author whenever the file declares one.
        #expect(!book.metadata.title.isEmpty)
        if try Self.declaresAuthor(url) {
            #expect(book.metadata.author.map { !$0.isEmpty } == true)
        }

        // The first chapter decompresses the whole text.
        var chapters: [ChapterContent] = []
        let firstTime = try clock.measure { chapters = [try book.chapter(at: 0)] }
        let convertTime = try clock.measure {
            chapters += try (1..<book.chapterCount).map { try book.chapter(at: $0) }
        }
        var toc: [TOCEntry] = []
        let tocTime = clock.measure { toc = book.toc }

        #expect(chapters.count >= 10)
        for (index, chapter) in chapters.enumerated() {
            #expect(!chapter.text.isEmpty, "chapter \(index) is empty")
            #expect(TextNormalizer.isNormalized(chapter.text))
            let replacements = chapter.text.unicodeScalars.count { $0 == "\u{FFFD}" }
            #expect(replacements * 1000 <= max(chapter.text.unicodeScalars.count, 1000), "chapter \(index): \(replacements) U+FFFD")
            let units = Array(chapter.text.utf16)
            for run in chapter.styleRuns {
                #expect(run.range.lowerBound >= 0 && run.range.upperBound <= units.count && !run.range.isEmpty)
            }
            #expect(chapter.attachments.count == units.count { $0 == 0xFFFC })
            for attachment in chapter.attachments {
                #expect(units.indices.contains(attachment.utf16Offset) && units[attachment.utf16Offset] == 0xFFFC)
            }
        }
        // Most chapters are titled.
        #expect(chapters.count { !$0.title.isEmpty } * 10 >= chapters.count * 9)

        // The table of contents: plausible length, every target inside its chapter, in
        // reading order, and titled the way Chinese novels are ("第…章").
        #expect(toc.count >= 10)
        for entry in toc {
            #expect(chapters.indices.contains(entry.chapterIndex))
            if chapters.indices.contains(entry.chapterIndex) {
                #expect((0...chapters[entry.chapterIndex].text.utf16.count).contains(entry.utf16Offset))
            }
        }
        #expect(zip(toc, toc.dropFirst()).allSatisfy { $0.position <= $1.position })
        let numbered = toc.count { $0.title.contains("第") && $0.title.contains("章") }
        #expect(numbered * 2 >= toc.count)

        // The cover is an image the system can decode, and so is every attachment.
        let cover = try book.resource(named: try #require(book.metadata.coverResource))
        #expect(Self.decodes(cover))
        let resources = Set(chapters.flatMap { $0.attachments.map(\.resourceName) })
        for name in resources {
            #expect(Self.decodes(try book.resource(named: name)), "\(name) does not decode")
        }

        let characters = chapters.reduce(0) { $0 + $1.text.count }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        print("""
            [RealMOBI] \(book.isKF8 ? "KF8" : "MOBI 6"), \(size / 1_000_000) MB: open \(openTime), \
            text and first chapter \(firstTime), the other \(chapters.count - 1) chapters \(convertTime), \
            toc \(tocTime) (\(toc.count) entries), \
            characters \(characters), front matter \(chapters.indices.filter { chapters[$0].isFrontMatter }), \
            attachments \(chapters.reduce(0) { $0 + $1.attachments.count }) (\(resources.count) distinct), \
            style runs \(chapters.reduce(0) { $0 + $1.styleRuns.count })
            """)
    }

    /// Re-opening a book just for its cover is cheap: no text is decompressed.
    @Test(.enabled(if: LocalMOBIBooks.isAvailable), arguments: LocalMOBIBooks.paths)
    func reopeningForTheCoverIsCheap(path: String) throws {
        _ = try Data(contentsOf: URL(fileURLWithPath: path))
        let clock = ContinuousClock()
        var data: Data?
        let time = try clock.measure {
            let book = try MOBIBook(url: URL(fileURLWithPath: path))
            data = try book.resource(named: try #require(book.metadata.coverResource))
        }
        #expect(data.map(Self.decodes) == true)
        #expect(time < .seconds(1))
        print("[RealMOBI] open and read the cover: \(time)")
    }

    /// The MOBI 6 half of a combined file reads too.
    @Test(.enabled(if: LocalMOBIBooks.isAvailable), arguments: LocalMOBIBooks.paths)
    func combinedFilesReadBothHalves(path: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
        let kf8 = try MOBIBook(data: data, fallbackTitle: "")
        let mobi6 = try MOBIBook(data: data, fallbackTitle: "", preferKF8: false)
        guard kf8.isKF8, !mobi6.isKF8 else { return }   // not a combined file
        #expect(mobi6.chapterCount >= 10)
        #expect(mobi6.toc.count >= 10)
        let middle = mobi6.chapterCount / 2
        #expect(!(try mobi6.chapter(at: middle)).text.isEmpty)
        print("[RealMOBI] combined: KF8 \(kf8.chapterCount) chapters, MOBI 6 \(mobi6.chapterCount) chapters")
    }

    private static func declaresAuthor(_ url: URL) throws -> Bool {
        let database = try PalmDatabase(data: try Data(contentsOf: url, options: .alwaysMapped))
        var headers = [try MOBIHeader(record: try #require(database.record(0)))]
        if let boundary = headers[0].exth.integer(EXTHRecords.kf8Boundary), let record = database.record(boundary) {
            headers.append(try MOBIHeader(record: record))
        }
        return headers.contains { !$0.exth.strings(EXTHRecords.author, encoding: $0.encoding).isEmpty }
    }

    static func decodes(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            return false
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}
