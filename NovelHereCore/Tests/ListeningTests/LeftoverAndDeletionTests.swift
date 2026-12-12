import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSControl
import TTSPlanning
import ListeningScheduler
@testable import Listening

/// What a killed process leaves (PLAN 6.7 rule 5, 11: the leftover is ended with nothing
/// kept at the next launch) and deleting a book in the order `BookCatalog` requires.
@MainActor @Suite(.serialized) struct LeftoverAndDeletionTests {
    /// The process dies with a response arriving. The next launch hands the partial piece
    /// to the scheduler, which ends it with nothing kept (decision 81: its transfer was never
    /// seen to end), and the piece is asked for again from its first sentence.
    @Test func aRelaunchDiscardsTheResponseThatWasArriving() async throws {
        let rig = ServicesRig()
        try await rig.launch()
        let configs = try await rig.importConfig()
        // With a first request size of 80 (design-2 §2.1) and no spoken titles, the first
        // piece is exactly what the 1x fixture audio says: its two sentences.
        try await rig.services.update(ListeningSettings.speaksChapterTitles, to: false)
        for id in configs { try await rig.services.setConfigFirstRequestSize(80, id: id) }
        let book = try await rig.importBook()
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2)
        let chapter = try await rig.chapter(0, of: book.id)
        #expect(rig.cloud.requests.first?.request.text == AzureAudio.text)
        rig.cloud.deliverPart(of: 0, share: 0.93)
        await rig.settle()
        #expect(rig.audioFiles().partial.count == 1)
        // Killed here: nothing more of the first process runs.

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        let report = await next.services.leftoverEnding.value
        #expect(report == LeftoverReport(discarded: 1))
        #expect(try next.pieceRows(bookID: book.id).isEmpty)
        #expect(next.audioFiles().partial.isEmpty)
        #expect(try next.storeProblems() == [])

        try await next.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await next.services.coordinator.play()
        await next.run(until: { !next.cloud.requests.isEmpty }, limit: 5)
        #expect(next.cloud.requests.first?.request.text.hasPrefix(chapter.sentences[1].ttsText) == true)
    }

    /// Deleting the book that plays: closed in the coordinator, forgotten by the scheduler,
    /// then audio, rows and directory. A response still arriving for it leaves nothing.
    @Test func deletingABookLeavesNoAudioRowsOrDirectory() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        let other = try await rig.importBook(TestContent.paragraphs[3])
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 10)
        #expect(!(try rig.pieceRows(bookID: book.id)).isEmpty)
        rig.cloud.holdAnswers(true)
        await rig.run(until: { rig.cloud.requests.contains { !$0.answered } }, limit: 10)
        #expect(rig.cloud.requests.contains { !$0.answered })

        try await rig.services.deleteBook(id: book.id)
        await rig.settle()
        #expect(rig.snapshot.book == nil)
        #expect(rig.snapshot.state == .idle)
        // Closed before anything of it went: playback never met a missing piece or chapter.
        #expect(rig.snapshot.lastError == nil)
        rig.cloud.holdAnswers(false)
        let sent = rig.cloud.requests.count
        await rig.run(for: 5)
        #expect(rig.cloud.requests.count == sent)

        #expect(try rig.pieceRows(bookID: book.id).isEmpty)
        // No file of the book's audio. The response that arrived after the deletion found
        // no book to store into; AudioStore leaves the empty directory it made for it to the
        // next reconciliation.
        let audioDirectory = rig.directory.appendingPathComponent("Audio/\(book.id)")
        let left = (FileManager.default.enumerator(atPath: audioDirectory.path)?.allObjects as? [String]) ?? []
        #expect(left.allSatisfy { name in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: audioDirectory.appendingPathComponent(name).path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        })
        #expect(!FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent("Books/\(book.id)").path))
        #expect(try rig.database.books.book(id: book.id) == nil)
        #expect(try rig.database.books.chapters(bookID: book.id).isEmpty)
        #expect(try await rig.database.positions.position(bookID: book.id, kind: .listening) == nil)
        #expect(try rig.storeProblems() == [])
        // The other book is untouched.
        #expect(try rig.database.books.book(id: other.id) != nil)
        #expect(FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent("Books/\(other.id)").path))

        let next = rig.relaunched()
        try await next.launch()
        #expect(!FileManager.default.fileExists(atPath: audioDirectory.path))
    }
}
