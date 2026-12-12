import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
@testable import Listening

/// An updated file of a book on the shelf (PLAN 2: "re-import of an updated file keeps
/// position and audio"): the import finds the earlier book, and replacing it leaves one
/// book, the earlier one, with the new file and its positions.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct BookReplacementTests {
    /// Writes `text` as `<name>.txt` in a directory of its own (the TXT's title is its name).
    static func file(named name: String, _ text: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nh-replace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name).txt")
        try Data(text.utf8).write(to: url)
        return url
    }

    static let updatedBook = TestContent.book + "\n第七章\n" + TestContent.paragraphs[3] + "\n"

    @Test func anUpdatedFileFindsTheBookItUpdates() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let older = try await rig.services.importBook(from: try Self.file(named: "故乡", TestContent.book)).book
        let other = try await rig.services.importBook(from: try Self.file(named: "社戏", TestContent.book + "\n尾声\n")).book
        let newer = try await rig.services.importBook(from: try Self.file(named: "故乡", Self.updatedBook)).book

        #expect(await rig.services.earlierVersion(of: newer)?.id == older.id)
        #expect(await rig.services.earlierVersion(of: older)?.id == newer.id)
        // Another title, or no other book of that title: none.
        #expect(await rig.services.earlierVersion(of: other) == nil)
        try await rig.services.deleteBook(id: older.id)
        #expect(await rig.services.earlierVersion(of: newer) == nil)
    }

    /// MOBI and AZW3 are one family whose member the file's content decides (a KF8 file
    /// named `.mobi` is AZW3), so an updated file in the other one finds the book too; any
    /// other format does not.
    @Test func mobiAndAZW3FindEachOther() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        func insert(_ format: BookFormat, title: String = "山路", author: String? = "某人") throws -> BookRecord {
            let book = BookRecord(
                id: UUID().uuidString, metadata: BookMetadata(title: title, author: author), format: format,
                sourceFileName: "source.\(format.rawValue)", toc: [], chapterCount: 1, importedAt: rig.dates.now())
            let content = ChapterContent(title: "一", text: "山路很窄。")
            try rig.database.books.insert(book, chapters: [ChapterRecord(bookID: book.id, index: 0, content: content, byteOffset: 0)])
            return book
        }
        let mobi = try insert(.mobi)
        let azw3 = try insert(.azw3)
        let epub = try insert(.epub)
        let otherAuthor = try insert(.azw3, author: "别人")

        #expect(await rig.services.earlierVersion(of: azw3)?.id == mobi.id)
        #expect(await rig.services.earlierVersion(of: mobi)?.id == azw3.id)
        #expect(await rig.services.earlierVersion(of: epub) == nil)
        #expect(await rig.services.earlierVersion(of: otherAuthor) == nil)
    }

    /// The earlier book takes the new file: its id, its reading position, one more
    /// chapter; the new copy is gone.
    @Test func replacingKeepsTheEarlierBookAndItsPosition() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let older = try await rig.services.importBook(from: try Self.file(named: "故乡", TestContent.book)).book
        let place = TextPosition(chapterIndex: 2, utf16Offset: 10)
        await rig.services.saveReadingPosition(place, bookID: older.id)
        let newer = try await rig.services.importBook(from: try Self.file(named: "故乡", Self.updatedBook)).book
        #expect(newer.id != older.id)

        let updated = try await rig.services.replaceBook(id: older.id, withImported: newer)
        await rig.settle()
        #expect(updated.id == older.id)
        #expect(updated.chapterCount == older.chapterCount + 1)
        #expect(try rig.database.books.books().map(\.id) == [older.id])
        #expect(try await rig.services.readingPosition(bookID: older.id) == place)
        #expect(rig.services.library.sourceFileURL(of: newer) == nil)
    }

    /// The earlier book was deleted meanwhile: nothing changes, the new copy stays.
    @Test func aBookDeletedMeanwhileIsNotReplaced() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let older = try await rig.services.importBook(from: try Self.file(named: "故乡", TestContent.book)).book
        let newer = try await rig.services.importBook(from: try Self.file(named: "故乡", Self.updatedBook)).book
        try await rig.services.deleteBook(id: older.id)

        await #expect(throws: BookReplacementFailure.importing(.unknownBook)) {
            try await rig.services.replaceBook(id: older.id, withImported: newer)
        }
        #expect(try rig.database.books.books().map(\.id) == [newer.id])
    }
}
