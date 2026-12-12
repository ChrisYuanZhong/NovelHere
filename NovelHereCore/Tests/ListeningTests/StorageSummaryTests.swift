import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSPlanning
@testable import Listening

/// Settings → Storage (design-3 §7.6): all of NovelHere's audio by kind, and Delete… of kept
/// or other stored audio, which never touches what a download holds, each book's resume
/// reserve or the playing book's wanted ahead window.
@MainActor
@Suite(.serialized)
struct StorageSummaryTests {
    /// A download of chapter 0 (held) and audio of chapters 4–5 that no download holds any
    /// more (bought by a download whose rows were then removed).
    private func ready() async throws -> (ServicesRig, BookRecord, held: DownloadID, other: Set<UUID>) {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        await rig.services.sceneBecameActive()
        let held = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(held, limit: 300))
        let gone = try await rig.startDownload(book, start: TextPosition(chapterIndex: 4, utf16Offset: 0))
        #expect(await rig.runUntilFinished(gone, limit: 400))
        let other = Set(try await rig.heldPieces(gone).map(\.id))
        try await rig.database.downloads.remove(id: gone)
        await rig.settle()
        #expect(await rig.services.downloadRunner.current.entry(gone) == nil)
        return (rig, book, held, other)
    }

    private func total(_ pieces: [PieceSummary]) -> Int64 {
        pieces.reduce(0) { $0 + Int64($1.byteCount) }
    }

    @Test func theSummaryCountsEachKindOnce() async throws {
        let (rig, book, held, other) = try await ready()
        defer { rig.removeFiles() }
        // A second download inside the first: its pieces count once in the total.
        let inner = try await rig.startDownload(book, end: TextPosition(chapterIndex: 0, utf16Offset: 200))
        #expect(await rig.runUntilFinished(inner, limit: 60))
        let heldPieces = try await rig.heldPieces(held)
        let rows = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }

        let summary = await rig.services.storageSummary()
        #expect(summary.downloadCount == 2)
        #expect(summary.downloads.byteCount == total(heldPieces))
        #expect(summary.other.byteCount == total(rows.filter { other.contains($0.id) }))
        #expect(summary.kept == .zero)
        #expect(summary.byteCount == total(rows))
        #expect(summary.freeBytes == rig.freeSpace.availableForImportantUsage())
    }

    @Test func deletingOtherAudioKeepsEveryDownload() async throws {
        let (rig, book, held, other) = try await ready()
        defer { rig.removeFiles() }
        let before = Set(try await rig.heldPieces(held).map(\.id))
        #expect(!other.isEmpty)

        try await rig.services.deleteStoredAudio(.other)
        let left = Set(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.map(\.id))
        #expect(left.isDisjoint(with: other))
        #expect(Set(try await rig.heldPieces(held).map(\.id)) == before)
        #expect(await rig.services.storageSummary().other == .zero)
        // Downloads are deleted from the list, never here.
        try await rig.services.deleteStoredAudio(.downloads)
        #expect(Set(try await rig.heldPieces(held).map(\.id)) == before)
    }

    @Test func deletingKeptAudioSparesTheResumeReserveAndUnpinsIt() async throws {
        let (rig, book, held, other) = try await ready()
        defer { rig.removeFiles() }
        let before = Set(try await rig.heldPieces(held).map(\.id))
        // Keep Everything pinned the other audio; the book is resumed in chapter 5, so the
        // audio of chapter 4 is behind the position and that of chapter 5 is its reserve.
        try await rig.services.audioStore.setPinned(true, ids: Array(other))
        var buffer = rig.services.pushedSettings?.buffer ?? ListeningSettings.buffer.defaultValue
        buffer.aheadMinutes = 1
        try await rig.services.update(ListeningSettings.buffer, to: buffer)
        let chapter = try #require(try rig.database.books.chapter(bookID: book.id, index: 5))
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 5, utf16Offset: 0), kind: .listening, bookID: book.id,
            chapterTextHash: chapter.textHash)
        #expect(await rig.services.storageSummary().kept.pieceCount == other.count)

        let pieces = try await rig.services.audioStore.retentionPieces()
        let reserved = await rig.services.reservedPieces(pieces).intersection(other)
        #expect(!reserved.isEmpty)
        #expect(reserved.count < other.count)

        try await rig.services.deleteStoredAudio(.kept)
        let rows = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }
        let left = Set(rows.map(\.id))
        #expect(left.intersection(other) == reserved)
        // What stays is ordinary audio now.
        #expect(rows.filter { reserved.contains($0.id) }.allSatisfy { !$0.isPinned })
        #expect(Set(try await rig.heldPieces(held).map(\.id)) == before)
        #expect(await rig.services.storageSummary().kept == .zero)
    }
}
