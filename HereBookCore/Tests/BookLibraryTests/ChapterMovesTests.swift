import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
import TTSPlanning
@testable import BookLibrary

/// Which old chapter a re-imported version's chapter is (`ChapterMoves`), and the rows that
/// follow it through `reimport` (PLAN 2: "re-import of an updated file keeps position and
/// audio").
@Suite struct ChapterMovesTests {
    /// Chapters whose text hashes are the given letters.
    static func chapters(_ hashes: String) -> [ChapterRecord] {
        hashes.enumerated().map { index, hash in
            ChapterRecord(
                bookID: "b", index: index, title: "\(index)", textByteRange: index..<index + 1, utf16Length: 1,
                textHash: String(hash))
        }
    }

    static func moves(_ old: String, _ new: String) -> [Int: Int] {
        ChapterMoves.between(old: chapters(old), new: chapters(new))
    }

    @Test func aPrefaceInFrontMovesEveryChapterUpOne() {
        #expect(Self.moves("abc", "pabc") == [0: 1, 1: 2, 2: 3])
    }

    @Test func aRemovedChapterHasNoPlaceAndTheOthersCloseUp() {
        #expect(Self.moves("axbc", "abc") == [0: 0, 2: 1, 3: 2])
    }

    @Test func aChapterEditedInPlaceKeepsItsIndex() {
        #expect(Self.moves("abc", "aBc") == [0: 0, 1: 1, 2: 2])
        // Edited and moved: still paired, in the gap between its unchanged neighbours.
        #expect(Self.moves("abc", "paBc") == [0: 1, 1: 2, 2: 3])
    }

    /// Every unchanged chapter is an anchor: an edit in one place and an insertion in
    /// another are each judged between their own neighbours.
    @Test func editsInSeveralPlacesAreJudgedBetweenTheirOwnNeighbours() {
        // `B` edited in place (paired), `x` inserted before `D`, edited too (not paired).
        #expect(Self.moves("aBcDe", "abcxde") == [0: 0, 1: 1, 2: 2, 4: 5])
    }

    @Test func repeatedChaptersAreMatchedFromTheEndsOfTheirGap() {
        // `e` (an empty illustration page, say) occurs twice: no anchor, matched in order.
        #expect(Self.moves("aeeb", "paeeb") == [0: 1, 1: 2, 2: 3, 3: 4])
        #expect(Self.moves("eabe", "peabe") == [0: 1, 1: 2, 2: 3, 3: 4])
    }

    @Test func chaptersSplitAnewAreNotMoved() {
        // Other TXT chapter rules: nothing in common, and not as many chapters.
        #expect(Self.moves("abc", "xy").isEmpty)
        #expect(Self.moves("", "xy").isEmpty)
        // A gap with more chapters on one side keeps only what its ends match.
        #expect(Self.moves("axyb", "azb") == [0: 0, 3: 2])
    }

    /// Through the library and real Storage: a re-import that puts a preface in front.
    @Test func aReimportWithAPrefaceInFrontMovesPositionsBookmarksAndAudio() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt")
        let book = try await fixture.importNew(url)
        let before = try fixture.database.books.chapters(bookID: book.id)
        let last = before.count - 1
        try await fixture.database.positions.save(
            TextPosition(chapterIndex: last, utf16Offset: 5), kind: .listening, bookID: book.id,
            chapterTextHash: before[last].textHash)
        try await fixture.database.positions.save(
            TextPosition(chapterIndex: 0, utf16Offset: 2), kind: .reading, bookID: book.id,
            chapterTextHash: before[0].textHash)
        let bookmark = Bookmark(
            bookID: book.id, position: TextPosition(chapterIndex: last, utf16Offset: 9),
            chapterTextHash: before[last].textHash, createdAt: LibraryFixture.start)
        try await fixture.database.bookmarks.save(bookmark)
        let piece = Self.piece(bookID: book.id, chapter: last)
        try fixture.database.audioPieces.insert(piece)

        let withPreface = SampleText.simplified.replacingOccurrences(
            of: "第一章 归乡", with: "序\n这是新版加的一段序言，说明为什么又印了一次。\n\n第一章 归乡")
        let updated = try fixture.write(try SampleText.data(withPreface, .utf8), named: "山路 新版.txt")
        let replaced = try await fixture.library.reimport(bookID: book.id, from: updated)
        let after = try fixture.database.books.chapters(bookID: book.id)
        try #require(replaced.chapterCount == before.count + 1)
        #expect(after[last + 1].textHash == before[last].textHash)

        let listening = try await fixture.database.positions.position(bookID: book.id, kind: .listening)
        #expect(listening?.position == TextPosition(chapterIndex: last + 1, utf16Offset: 5))
        let reading = try await fixture.database.positions.position(bookID: book.id, kind: .reading)
        #expect(reading?.position.chapterIndex == after.firstIndex { $0.textHash == before[0].textHash })
        #expect(try await fixture.database.bookmarks.bookmarks(bookID: book.id).map(\.position)
            == [TextPosition(chapterIndex: last + 1, utf16Offset: 9)])
        #expect(try fixture.database.audioPieces.record(id: piece.id)?.piece.chapterIndex == last + 1)
        // The file stays where it is: its name is stored with the row.
        #expect(try fixture.database.audioPieces.record(id: piece.id)?.fileName == piece.fileName)
    }

    static func piece(bookID: String, chapter: Int) -> PieceRecord {
        let voice = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-TestNeural", outputFormat: "mp3-24k")
        let piece = StoredPiece(
            bookID: bookID, chapterIndex: chapter, utf16Range: 0..<4,
            sentences: [StoredPiece.SentenceEntry(utf16Range: 0..<4, hash: SentenceHash(ttsText: "第二章。"))],
            fingerprint: voice, duration: 0, byteCount: 0, createdAt: LibraryFixture.start)
        return PieceRecord(piece: piece, fileName: "\(bookID)/\(chapter)/\(piece.id.uuidString).mp3", state: .partial)
    }
}
