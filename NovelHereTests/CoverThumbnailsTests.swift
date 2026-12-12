import CoreModel
import Foundation
import ImageIO
import ListeningContracts
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import NovelHere

/// Decision 117: a cover box shows the book's own cover whenever it has one that can be
/// read, and its generated cover otherwise; a Replace is looked up again; Siri and
/// Shortcuts get the same.
struct CoverThumbnailsTests {
    private static let imported = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func aStoredCoverWinsAndABookWithoutOneGetsTheGeneratedCover() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cover = try Self.png(in: folder, width: 300, height: 450)
        let thumbnails = CoverThumbnails()

        let withCover = CoverThumbnails.Key(bookID: "a", importedAt: Self.imported, maxPixels: 90)
        guard case .picture(let image) = await thumbnails.thumbnail(withCover, coverFile: { cover }) else {
            Issue.record("A stored cover was not shown")
            return
        }
        #expect(image.size == CGSize(width: 60, height: 90))
        #expect(thumbnails.cached(withCover)?.isPicture == true)

        let without = CoverThumbnails.Key(bookID: "b", importedAt: Self.imported, maxPixels: 90)
        #expect(await thumbnails.thumbnail(without, coverFile: { nil }).isGenerated)
        // Known at every size of that import, without the disk.
        #expect(thumbnails.cached(CoverThumbnails.Key(bookID: "b", importedAt: Self.imported, maxPixels: 600))?.isGenerated == true)
    }

    /// "Replace" with a file that has a cover: the new import is looked up and shows it.
    @Test func aReplaceThatBringsACoverShowsIt() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let thumbnails = CoverThumbnails()
        let before = CoverThumbnails.Key(bookID: "a", importedAt: Self.imported, maxPixels: 90)
        #expect(await thumbnails.thumbnail(before, coverFile: { nil }).isGenerated)

        let cover = try Self.png(in: folder, width: 40, height: 60)
        let after = CoverThumbnails.Key(bookID: "a", importedAt: Self.imported + 60, maxPixels: 90)
        #expect(thumbnails.cached(after) == nil)
        #expect(await thumbnails.thumbnail(after, coverFile: { cover }).isPicture)
    }

    /// A cover file that can't be read shows the generated cover and is tried again.
    @Test func anUnreadableCoverIsTriedAgain() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let broken = folder.appendingPathComponent("cover.jpg")
        try Data("not a picture".utf8).write(to: broken)
        let thumbnails = CoverThumbnails()
        let key = CoverThumbnails.Key(bookID: "a", importedAt: Self.imported, maxPixels: 90)
        #expect(await thumbnails.thumbnail(key, coverFile: { broken }).isGenerated)
        #expect(thumbnails.cached(key) == nil)
    }

    /// What a box shows before a lookup answers: the cover known for the key; at once, the
    /// generated cover of an import whose file named none (even over the book's last
    /// picture: a Replace by a file without a cover); while a new import or size is looked
    /// up, the same book's last cover; never another book's; else nothing yet.
    @Test func whatABoxShowsBeforeTheLookupAnswers() {
        typealias Key = CoverThumbnails.Key
        let key = Key(bookID: "a", importedAt: Self.imported, maxPixels: 90)
        let earlier = Key(bookID: "a", importedAt: Self.imported - 60, maxPixels: 90)
        let smaller = Key(bookID: "a", importedAt: Self.imported, maxPixels: 45)
        let other = Key(bookID: "b", importedAt: Self.imported, maxPixels: 90)
        let picture = CoverThumbnails.Cover.picture(UIImage())
        func shown(_ namesCover: Bool?, cached: CoverThumbnails.Cover? = nil, last: (key: Key, cover: CoverThumbnails.Cover)? = nil)
            -> CoverThumbnails.Cover?
        {
            CoverThumbnails.shown(for: key, namesCover: namesCover, cached: cached, last: last)
        }

        #expect(shown(true, cached: picture, last: (earlier, .generated))?.isPicture == true)
        #expect(shown(nil, cached: .generated, last: (other, picture))?.isGenerated == true)
        #expect(shown(false)?.isGenerated == true)
        #expect(shown(false, last: (earlier, picture))?.isGenerated == true)
        #expect(shown(true, last: (earlier, picture))?.isPicture == true)
        #expect(shown(nil, last: (smaller, .generated))?.isGenerated == true)
        #expect(shown(true, last: (other, picture)) == nil)
        #expect(shown(true) == nil)
        #expect(shown(nil) == nil)
    }

    /// A book's import names a cover when its file did.
    @Test func anImportNamesACoverWhenItsFileDid() {
        var book = BookRecord(
            id: "a", metadata: BookMetadata(title: "故乡", author: "鲁迅"), format: .txt, sourceFileName: "source.txt",
            toc: [], chapterCount: 1, importedAt: Self.imported)
        #expect(BookImport(book) == BookImport(importedAt: Self.imported, namesCover: false))
        book.metadata.coverResource = "OEBPS/cover.jpg"
        #expect(BookImport(book).namesCover)
    }

    /// Siri and the Shortcuts app get the stored cover as a JPEG, else (none, or one that
    /// can't be read) the generated cover as a PNG.
    @Test func theIntentsGetTheStoredCoverElseTheGeneratedOne() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stored = try Self.png(in: folder, width: 300, height: 450)
        let broken = folder.appendingPathComponent("cover.jpg")
        try Data("not a picture".utf8).write(to: broken)
        let generated = GeneratedCover(title: "故乡", author: "鲁迅")
        let drawn = try #require(CoverThumbnail.data(of: generated))

        #expect(try Self.type(of: #require(CoverThumbnail.data(at: stored, else: generated))) == UTType.jpeg.identifier)
        #expect(CoverThumbnail.data(at: nil, else: generated) == drawn)
        #expect(CoverThumbnail.data(at: broken, else: generated) == drawn)
        #expect(Self.type(of: drawn) == UTType.png.identifier)
    }

    @Test func theKeysSeparateImportsAndSizes() {
        let key = CoverThumbnails.Key(bookID: "a", importedAt: Self.imported, maxPixels: 90)
        let larger = CoverThumbnails.Key(bookID: "a", importedAt: Self.imported, maxPixels: 180)
        let replaced = CoverThumbnails.Key(bookID: "a", importedAt: Self.imported + 1, maxPixels: 90)
        let other = CoverThumbnails.Key(bookID: "b", importedAt: Self.imported, maxPixels: 90)
        #expect(key.cacheKey != larger.cacheKey)
        #expect(key.bookKey == larger.bookKey)
        #expect(key.bookKey != replaced.bookKey)
        #expect(key.bookKey != other.bookKey)
    }

    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nh-covers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func type(of data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    /// A gray PNG cover.
    private static func png(in folder: URL, width: CGFloat, height: CGFloat) throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let url = folder.appendingPathComponent("cover.png")
        try #require(image.pngData()).write(to: url)
        return url
    }
}

extension CoverThumbnails.Cover {
    var isPicture: Bool {
        if case .picture = self { true } else { false }
    }

    var isGenerated: Bool {
        if case .generated = self { true } else { false }
    }
}
