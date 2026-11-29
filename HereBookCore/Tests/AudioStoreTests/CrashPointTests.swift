@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// The process ends between two steps of the write path. Each test stops a store at one
/// such point (a failing step, or a sink that is simply dropped), makes a new store over
/// the same root and index, and reconciles: what remains is either a valid indexed piece
/// or nothing that counts as audio.
@Suite(.timeLimit(.minutes(1)))
struct CrashPointTests {
    let fixture = Fixture()
    let sentences = makeSentences(6)

    private func coveredSentences(_ store: AudioStore) async throws -> [Int] {
        let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        return sentences.indices.filter(coverage.isCovered)
    }

    @Test func killedAfterTheRowAndBeforeTheFile() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        fixture.faults.fail(.create, code: EIO)
        fixture.index.fail(.remove)
        await #expect(throws: PieceWriteError.io(code: EIO)) { _ = try await fixture.store().openSink(for: planned) }
        #expect(fixture.index.rows.map(\.state) == [.partial])
        fixture.faults.clear()
        fixture.index.heal()

        let relaunched = fixture.store()
        let result = try await relaunched.reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(result.removedRows == 1)
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func killedBeforeAnyByteArrived() async throws {
        _ = try await fixture.store().openSink(for: plannedPiece(sentences, 0..<3))
        #expect(fixture.fileNames.count == 1)

        let result = try await fixture.store().reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(result.removedRows == 1)
        #expect(result.removedFiles == 1)
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func killedWhileTheResponseArrived() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        do {
            let sink = try await fixture.store().openSink(for: planned)
            try await sink.append(audio(2_880))
        }

        let relaunched = fixture.store()
        // Until it is salvaged the leftover is not audio.
        #expect(try await coveredSentences(relaunched) == [])
        let result = try await relaunched.reconcile()

        let leftover = try #require(result.leftovers.first)
        #expect(result.leftovers.count == 1)
        #expect(result.removedRows == 0 && result.removedFiles == 0)
        #expect(leftover.sink.pieceID == planned.id)
        #expect(leftover.record.state == .partial)
        #expect(leftover.record.piece.sentences == planned.sentences)
        // Sealed: the analysis reads to the end and stops.
        #expect(await leftover.sink.bytes.progress() == PieceByteProgress(availableBytes: 2_880, hasEnded: true))
        #expect(try await readAll(leftover.sink.bytes) == audio(2_880))
        await #expect(throws: PieceWriteError.closed) { try await leftover.sink.append(audio(10)) }
        #expect(try await coveredSentences(relaunched) == [])
        #expect(await relaunched.unsettledSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences) == [0..<3])
        #expect(fixture.events(.leftoversFound) == [StorageDiagnostic(.leftoversFound, count: 1)])

        let kept = try await leftover.sink.fail(keeping: salvage(planned, keeping: 2, byteCount: 1_440, seconds: 6))

        #expect(kept?.sentences.count == 2)
        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .complete)
        #expect(fixture.fileNames == [row.fileName])
        #expect(fixture.contents(row.fileName) == audio(2_880).prefix(1_440))
        #expect(try await coveredSentences(relaunched) == [0, 1])
    }

    @Test func killedBetweenSyncAndRename() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await fixture.store().openSink(for: planned)
        try await sink.append(audio(1_440))
        fixture.faults.fail(.rename, code: EIO)
        await #expect(throws: PieceWriteError.io(code: EIO)) { _ = try await sink.finish(timing(10, sentences: 3)) }
        fixture.faults.clear()
        let name = try #require(fixture.index.row(planned.id)).fileName
        #expect(fixture.fileNames == [name + ".partial"])

        let relaunched = fixture.store()
        let leftover = try #require(try await relaunched.reconcile().leftovers.first)
        #expect(try await coveredSentences(relaunched) == [])
        _ = try await leftover.sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 1_440, seconds: 10))

        #expect(fixture.index.row(planned.id)?.state == .complete)
        #expect(fixture.fileNames == [name])
        #expect(try await coveredSentences(relaunched) == [0, 1, 2])
    }

    @Test func killedBetweenRenameAndIndexUpdateWhileFinishing() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await fixture.store().openSink(for: planned)
        try await sink.append(audio(1_440))
        fixture.index.fail(.update)
        await #expect(throws: PieceWriteError.index) { _ = try await sink.finish(timing(10, sentences: 3)) }
        fixture.index.heal()
        let name = try #require(fixture.index.row(planned.id)).fileName
        #expect(fixture.fileNames == [name])

        let relaunched = fixture.store()
        let result = try await relaunched.reconcile()

        // Neither a row without a file nor a complete piece: a leftover.
        #expect(result.removedRows == 0 && result.removedFiles == 0)
        #expect(fixture.index.row(planned.id)?.state == .partial)
        #expect(try await coveredSentences(relaunched) == [])
        let leftover = try #require(result.leftovers.first)
        #expect(await leftover.sink.bytes.progress() == PieceByteProgress(availableBytes: 1_440, hasEnded: true))
        #expect(try await readAll(leftover.sink.bytes) == audio(1_440))

        // Also a leftover that is in fact whole is ended as a cut response (`PieceSink`).
        await #expect(throws: PieceWriteError.invalidSalvage) {
            _ = try await leftover.sink.finish(timing(10, sentences: 3))
        }
        let stored = try await leftover.sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 1_440, seconds: 10))

        #expect(stored?.byteCount == 1_440)
        #expect(stored?.sentences.count == 3)
        #expect(fixture.index.row(planned.id)?.state == .complete)
        #expect(fixture.fileNames == [name])
        // The rename happened before the kill and is skipped now.
        #expect(fixture.journal.count("file.rename") == 1)
    }

    @Test func killedBetweenRenameAndIndexUpdateWhileSalvaging() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await fixture.store().openSink(for: planned)
        try await sink.append(audio(3_000))
        fixture.index.fail(.update)
        await #expect(throws: PieceWriteError.index) {
            try await sink.fail(keeping: salvage(planned, keeping: 2, byteCount: 1_440, seconds: 6))
        }
        fixture.index.heal()
        let name = try #require(fixture.index.row(planned.id)).fileName
        #expect(fixture.contents(name)?.count == 1_440)
        #expect(fixture.index.row(planned.id)?.piece.sentences.count == 3)

        let relaunched = fixture.store()
        let leftover = try #require(try await relaunched.reconcile().leftovers.first)
        #expect(await leftover.sink.bytes.progress() == PieceByteProgress(availableBytes: 1_440, hasEnded: true))
        #expect(try await coveredSentences(relaunched) == [])
        // The row still names three sentences: completing it from the row would be wrong.
        #expect(leftover.record.piece.sentences.count == 3)

        let kept = try await leftover.sink.fail(keeping: salvage(planned, keeping: 2, byteCount: 1_440, seconds: 6))

        #expect(kept?.sentences.count == 2)
        #expect(fixture.index.row(planned.id)?.state == .complete)
        #expect(fixture.fileNames == [name])
        #expect(fixture.journal.count("file.rename") == 1)
        #expect(try await coveredSentences(relaunched) == [0, 1])
    }

    @Test func killedBetweenTheCutAndTheRename() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await fixture.store().openSink(for: planned)
        try await sink.append(audio(3_000))
        fixture.faults.fail(.rename, code: EIO)
        await #expect(throws: PieceWriteError.io(code: EIO)) {
            try await sink.fail(keeping: salvage(planned, keeping: 2, byteCount: 1_440, seconds: 6))
        }
        fixture.faults.clear()
        let name = try #require(fixture.index.row(planned.id)).fileName
        #expect(fixture.contents(name + ".partial")?.count == 1_440)

        let leftover = try #require(try await fixture.store().reconcile().leftovers.first)
        #expect(await leftover.sink.bytes.progress().availableBytes == 1_440)
        // A cut that asks for more than is left is refused; one inside it is taken.
        await #expect(throws: PieceWriteError.invalidSalvage) {
            try await leftover.sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 3_000, seconds: 12))
        }
        let kept = try await leftover.sink.fail(keeping: salvage(planned, keeping: 1, byteCount: 720, seconds: 3))

        #expect(kept?.byteCount == 720)
        #expect(fixture.contents(name) == audio(3_000).prefix(720))
        #expect(fixture.fileNames == [name])
    }

    @Test func killedBetweenRemovingTheRowAndTheFile() async throws {
        let sink = try await fixture.store().openSink(for: plannedPiece(sentences, 0..<3))
        try await sink.append(audio(1_440))
        fixture.faults.fail(.unlink, code: EIO)
        try await sink.fail(keeping: nil)
        fixture.faults.clear()
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.count == 1)

        let result = try await fixture.store().reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(result.removedFiles == 1)
        #expect(result.freedBytes == 1_440)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func killedBetweenEvictingARowAndItsFile() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<3))
        fixture.faults.fail(.unlink, code: EIO)
        let policy = BufferPolicy(settings: BufferSettings(sizeCapBytes: 0))
        #expect(try await store.applyRetention(policy, resumePositions: [:]).pieceIDs == [stored.id])
        fixture.faults.clear()
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.count == 1)

        #expect(try await fixture.store().reconcile().removedFiles == 1)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func aStoredPieceSurvivesEveryRelaunch() async throws {
        let stored = try await storeComplete(fixture.store(), plannedPiece(sentences, 0..<3), bytes: audio(1_440))

        let relaunched = fixture.store()
        let result = try await relaunched.reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(result.removedRows == 0 && result.removedFiles == 0)
        #expect(fixture.index.rows.map(\.piece) == [stored])
        #expect(try await coveredSentences(relaunched) == [0, 1, 2])
        #expect(try await readAll(try await relaunched.bytes(for: stored.id)) == audio(1_440))
    }
}
