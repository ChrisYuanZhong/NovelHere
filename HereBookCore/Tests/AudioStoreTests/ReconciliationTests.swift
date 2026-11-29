@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// The index and the files disagree; `reconcile` decides by facts (PLAN 11).
@Suite(.timeLimit(.minutes(1)))
struct ReconciliationTests {
    let fixture = Fixture()
    let sentences = makeSentences(8)

    @Test func rowsWithoutAudioAndFilesWithoutRowsAreRemoved() async throws {
        let first = fixture.store()
        let healthy = try await storeComplete(first, plannedPiece(sentences, 0..<2), bytes: audio(1_440))
        let missing = try await storeComplete(first, plannedPiece(sentences, 2..<4), bytes: audio(1_440))
        let shortened = try await storeComplete(first, plannedPiece(sentences, 4..<6), bytes: audio(1_440))
        let emptied = try await storeComplete(first, plannedPiece(sentences, 6..<7), bytes: audio(1_440))
        let unusable = plannedPiece(sentences, 7..<8)
        try await first.recordUnusable(unusable)
        func name(_ piece: StoredPiece) throws -> String { try #require(fixture.index.row(piece.id)).fileName }

        try FileManager.default.removeItem(at: fixture.url(try name(missing)))
        try audio(700).write(to: fixture.url(try name(shortened)))
        try Data().write(to: fixture.url(try name(emptied)))
        try fixture.plant("\(bookA)/0/\(UUID().uuidString.lowercased()).mp3", audio(300))
        try fixture.plant("\(bookA)/0/\(UUID().uuidString.lowercased()).mp3.partial", audio(200))
        try fixture.plant("notes.txt", audio(10))
        try fixture.plant("\(bookB)/4/\(UUID().uuidString.lowercased()).mp3.partial", audio(50))
        try FileManager.default.createDirectory(at: fixture.url("\(bookB)/9"), withIntermediateDirectories: true)
        let callsBefore = fixture.journal.entries.count

        let result = try await fixture.store().reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(result.removedRows == 3)
        // The shortened and the emptied file, and four files no row stood for.
        #expect(result.removedFiles == 6)
        #expect(result.freedBytes == 700 + 0 + 300 + 200 + 10 + 50)
        #expect(fixture.index.rows.map(\.id) == [healthy.id, unusable.id])
        #expect(fixture.index.row(unusable.id)?.state == .unusable)
        #expect(fixture.fileNames == [try name(healthy)])
        // Directories that held nothing else are gone too.
        #expect(!fixture.exists(bookB))
        #expect(fixture.events(.reconciled).last == StorageDiagnostic(.reconciled, count: 9, bytes: 1_260))
        #expect(fixture.events(.leftoversFound).isEmpty)
        // The pass reads summaries: no row is decoded in full.
        let calls = fixture.journal.entries.dropFirst(callsBefore).filter { $0.hasPrefix("index.") }
        #expect(calls == ["index.summaries", "index.remove"])
    }

    @Test func aRowIsRemovedBeforeItsFile() async throws {
        let stored = try await storeComplete(fixture.store(), plannedPiece(sentences, 0..<2), bytes: audio(1_440))
        try audio(700).write(to: fixture.url(try #require(fixture.index.row(stored.id)).fileName))
        let before = fixture.journal.entries.count

        try await fixture.store().reconcile()

        let steps = fixture.journal.entries.dropFirst(before).filter { $0 == "index.remove" || $0 == "file.unlink" }
        #expect(steps == ["index.remove", "file.unlink"])
    }

    @Test func aFileStaysWhileItsRowCannotBeRemoved() async throws {
        let stored = try await storeComplete(fixture.store(), plannedPiece(sentences, 0..<2), bytes: audio(1_440))
        let name = try #require(fixture.index.row(stored.id)).fileName
        try audio(700).write(to: fixture.url(name))

        fixture.index.fail(.remove)
        let result = try await fixture.store().reconcile()

        #expect(result.removedRows == 0 && result.removedFiles == 0)
        #expect(fixture.fileNames == [name])
        #expect(fixture.index.rows.count == 1)
    }

    @Test func anIndexThatCannotBeReadChangesNothing() async throws {
        let stored = try await storeComplete(fixture.store(), plannedPiece(sentences, 0..<2))
        try fixture.plant("\(bookA)/0/orphan.mp3", audio(300))

        fixture.index.fail(.summaries)
        await #expect(throws: AudioStoreError.index) { try await fixture.store().reconcile() }

        #expect(fixture.fileNames.count == 2)
        #expect(fixture.index.rows.map(\.id) == [stored.id])
    }

    @Test func whatCannotBeExaminedIsNotRemoved() async throws {
        let stored = try await storeComplete(fixture.store(), plannedPiece(sentences, 0..<2), bytes: audio(1_440))
        let leftoverPiece = plannedPiece(sentences, 2..<4)
        do {
            let sink = try await fixture.store().openSink(for: leftoverPiece)
            try await sink.append(audio(720))
        }
        let chapter = fixture.url("\(bookA)/0").path
        // As on a device whose data is not available yet: nothing below can be examined.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chapter)

        let locked = try await fixture.store().reconcile()

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: chapter)
        #expect(locked.removedRows == 0 && locked.removedFiles == 0)
        #expect(locked.leftovers.isEmpty)
        #expect(fixture.index.rows.map(\.id) == [stored.id, leftoverPiece.id])
        #expect(fixture.fileNames.count == 2)

        // Once it can be examined, the same state reconciles as usual.
        let unlocked = try await fixture.store().reconcile()
        #expect(unlocked.leftovers.map(\.sink.pieceID) == [leftoverPiece.id])
        #expect(unlocked.removedRows == 0 && unlocked.removedFiles == 0)
    }

    @Test func aRowWhoseFileNameLeavesTheRootIsARowWithoutAFile() async throws {
        try FileManager.default.createDirectory(at: fixture.base, withIntermediateDirectories: true)
        let outside = fixture.base.appendingPathComponent("outside.mp3")
        try audio(1_440).write(to: outside)
        var piece = plannedPiece(sentences, 0..<2)
        piece.byteCount = 1_440
        piece.duration = 10
        func insertRow() throws {
            try fixture.index.insert(PieceRecord(piece: piece, fileName: "../outside.mp3", state: .complete))
        }
        let store = fixture.store()

        try insertRow()
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: piece.id) }
        #expect(try await store.reconcile().removedRows == 1)
        #expect(fixture.index.rows.isEmpty)

        try insertRow()
        try await store.remove(ids: [piece.id])
        #expect(fixture.index.rows.isEmpty)
        // Whatever the row said, nothing outside the root was opened or deleted.
        #expect(try Data(contentsOf: outside) == audio(1_440))
    }

    @Test func aResponseThatIsStillArrivingIsNotTouched() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(720))
        let empty = try await store.openSink(for: plannedPiece(sentences, 3..<5))

        let result = try await store.reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(result.removedRows == 0 && result.removedFiles == 0)
        #expect(fixture.index.rows.map(\.state) == [.partial, .partial])
        #expect(fixture.fileNames.count == 2)
        try await sink.append(audio(720, seed: 1))
        #expect(try await sink.finish(timing(10, sentences: 3)).byteCount == 1_440)
        try await empty.append(audio(100))
        #expect(try await empty.finish(timing(2, sentences: 2)).byteCount == 100)
    }

    @Test func leftoversThatAreNotSettledAreHandedBackAgain() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        do {
            let sink = try await fixture.store().openSink(for: planned)
            try await sink.append(audio(1_440))
        }
        let relaunched = fixture.store()

        let first = try await relaunched.reconcile()
        let second = try await relaunched.reconcile()

        #expect(first.leftovers.map(\.sink.pieceID) == [planned.id])
        #expect(second.leftovers.map(\.sink.pieceID) == [planned.id])
        #expect(fixture.events(.leftoversFound).count == 1)
        #expect(fixture.fileNames.count == 1)

        // Both objects are the one sink: ending either ends it.
        _ = try await second.leftovers[0].sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 1_440, seconds: 10))
        await #expect(throws: PieceWriteError.closed) { try await first.leftovers[0].sink.fail(keeping: nil) }
        #expect(try await relaunched.reconcile().leftovers.isEmpty)
        #expect(fixture.index.row(planned.id)?.state == .complete)
    }

    @Test func leftoversComeBackInIndexOrderWithTheirRecords() async throws {
        let later = plannedPiece(sentences, 4..<6)
        let earlier = plannedPiece(sentences, 0..<2)
        do {
            let store = fixture.store()
            for piece in [later, earlier] {
                let sink = try await store.openSink(for: piece)
                try await sink.append(audio(720))
            }
        }
        let before = fixture.journal.entries.count

        let result = try await fixture.store().reconcile()

        #expect(result.leftovers.map(\.record.id) == [earlier.id, later.id])
        #expect(result.leftovers.map(\.record.piece.sentences) == [earlier.sentences, later.sentences])
        // A full record is read for a leftover and for nothing else.
        let calls = fixture.journal.entries.dropFirst(before).filter { $0.hasPrefix("index.") }
        #expect(calls.sorted() == ["index.record", "index.record", "index.summaries"])
    }

    @Test func aDiscardedLeftoverLeavesNothing() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        do {
            let sink = try await fixture.store().openSink(for: planned)
            try await sink.append(audio(1_440))
        }
        let leftover = try #require(try await fixture.store().reconcile().leftovers.first)
        let source = leftover.sink.bytes

        try await leftover.sink.fail(keeping: nil)

        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
        await #expect(throws: PieceReadError.removed) { _ = try await source.read(at: 0, maxLength: 10) }
    }
}
