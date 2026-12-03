@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// Reading a piece while it arrives (`PieceSink.bytes`, the scheduler's analysis) and after it
/// was stored (`bytes(for:)`, playback) (`PieceByteSource`).
@Suite(.timeLimit(.minutes(1)))
struct ReaderTests {
    let fixture = Fixture()
    let sentences = makeSentences(6)

    @Test func aResponseIsReadFromItsStartWhileItArrives() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        let source = sink.bytes
        let reader = Task { try await readAll(source, chunk: 333) }

        var sent = Data()
        for part in 0..<6 {
            let chunk = audio(700, seed: part)
            try await sink.append(chunk)
            sent.append(chunk)
            await Task.yield()
        }
        await sink.seal()

        #expect(try await reader.value == sent)
    }

    @Test func manyReadersFollowOneWriterWithoutMissingAWakeUp() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        let source = sink.bytes
        let readers = (0..<8).map { reader in
            Task { try await readAll(source, chunk: 50 + reader * 37) }
        }

        var sent = Data()
        for part in 0..<300 {
            let chunk = audio(1 + part % 97, seed: part)
            try await sink.append(chunk)
            sent.append(chunk)
            if part % 7 == 0 { await Task.yield() }
        }
        await sink.seal()

        // A reader that missed a wake-up would never return.
        for reader in readers {
            #expect(try await reader.value == sent)
        }
    }

    @Test func aReaderSuspendsUntilAByteExistsAtItsOffset() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        try await sink.append(audio(100))
        let source = sink.bytes
        let returned = Flag()
        let reader = Task {
            let data = try await source.read(at: 100, maxLength: 50)
            returned.set()
            return data
        }

        await settle()
        #expect(!returned.isSet)

        try await sink.append(audio(10, seed: 3))
        // As soon as one byte exists, not when `maxLength` are there.
        #expect(try await reader.value == audio(10, seed: 3))
    }

    @Test func aReadReturnsAtMostWhatWasAskedFor() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        try await sink.append(audio(1_000))

        #expect(try await sink.bytes.read(at: 0, maxLength: 64) == audio(1_000).prefix(64))
        #expect(try await sink.bytes.read(at: 990, maxLength: 64) == audio(1_000).suffix(10))
        #expect(try await sink.bytes.read(at: 500, maxLength: 0).count == 1)
    }

    @Test func aCanceledReaderReturnsAtOnceAndDisturbsNobody() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(100))
        let source = sink.bytes
        let canceled = Task { try await source.read(at: 100, maxLength: 50) }
        let patient = Task { try await source.read(at: 100, maxLength: 50) }
        await settle()

        canceled.cancel()

        await #expect(throws: CancellationError.self) { _ = try await canceled.value }
        // The other reader is still waiting, and the writer goes on.
        try await sink.append(audio(50, seed: 4))
        #expect(try await patient.value == audio(50, seed: 4))
        #expect(try await sink.finish(timing(10, sentences: 3)).byteCount == 150)

        let alreadyCanceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await source.read(at: 0, maxLength: 50)
        }
        await #expect(throws: CancellationError.self) { _ = try await alreadyCanceled.value }
    }

    /// Decision 81: a broken transfer keeps nothing, and its reader (the scheduler's
    /// analysis; nothing of it plays, decision 83) reads what arrived. A reader waiting at
    /// the end of the bytes learns that they are not whole there, never in front of a byte
    /// that arrived, and never from an end a whole response would have.
    @Test func aReaderAtTheEndOfABrokenTransferLearnsItThere() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        try await sink.append(audio(100))
        let source = sink.bytes
        let suspended = Task { try await source.read(at: 100, maxLength: 50) }
        await settle()

        try await sink.fail()

        await #expect(throws: PieceReadError.broken) { _ = try await suspended.value }
        #expect(try await source.read(at: 0, maxLength: 500) == audio(100))
        await #expect(throws: PieceReadError.broken) { _ = try await source.read(at: 100, maxLength: 50) }
        // Nobody else finds the piece.
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    /// A reader that is behind the arrival edge still has every byte that arrived after the
    /// row and the file's name are gone.
    @Test func aReaderBehindABrokenTransferReadsEveryByteThatArrived() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        let arrived = audio(3_000, seed: 2)
        try await sink.append(arrived)
        let source = sink.bytes
        #expect(try await source.read(at: 0, maxLength: 200) == arrived.prefix(200))

        try await sink.fail()

        var read = arrived.prefix(200)
        while read.count < arrived.count {
            read += try await source.read(at: read.count, maxLength: 700)
        }
        #expect(read == arrived)
        await #expect(throws: PieceReadError.broken) { _ = try await source.read(at: read.count, maxLength: 1) }
    }

    /// A transfer that ended clean and was then failed (a silent answer, a store failure
    /// after the end) keeps the end its readers have: it is not broken.
    @Test func aSealedSinkThatFailsKeepsItsEnd() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        try await sink.append(audio(100))
        await sink.seal()
        let source = sink.bytes

        try await sink.fail()

        #expect(try await source.read(at: 0, maxLength: 500) == audio(100))
        #expect(try await source.read(at: 100, maxLength: 50).isEmpty)
    }

    // MARK: - By id

    @Test func aStoredPieceIsReadByIDAlsoAfterARelaunch() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<3), bytes: audio(2_880))

        let source = try await store.bytes(for: stored.id)
        #expect(try await readAll(source) == audio(2_880))
        #expect(try await source.read(at: 2_880, maxLength: 10).isEmpty)

        let relaunched = fixture.store()
        let first = try await relaunched.bytes(for: stored.id)
        let second = try await relaunched.bytes(for: stored.id)
        async let one = readAll(first, chunk: 100)
        async let two = readAll(second, from: 1_000, chunk: 77)
        #expect(try await one == audio(2_880))
        #expect(try await two == audio(2_880).suffix(1_880))
    }

    @Test func thereAreNoBytesForWhatIsNotStoredAudio() async throws {
        let store = fixture.store()
        let unusable = plannedPiece(sentences, 3..<4)
        try await store.recordUnusable(unusable)

        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: UUID()) }
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: unusable.id) }
    }

    /// Decision 83: only a stored piece is audio that plays. A piece whose sink is open has
    /// no bytes by id, however much of it has arrived, also once its bytes have ended; it
    /// has them once the sink has stored it, and a piece whose transfer broke never does.
    @Test func bytesByIDAreThoseOfAStoredPieceOnly() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: planned.id) }
        try await sink.append(audio(900))
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: planned.id) }
        await sink.seal()
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: planned.id) }

        _ = try await sink.finish(timing(10, sentences: 3))

        #expect(try await readAll(try await store.bytes(for: planned.id)) == audio(900))

        let broken = plannedPiece(sentences, 3..<6)
        let brokenSink = try await store.openSink(for: broken)
        try await brokenSink.append(audio(900))
        try await brokenSink.fail()
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: broken.id) }
    }

    @Test func aSourceTakenWhileArrivingServesTheStoredPieceUntilItIsRemoved() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(900))
        let source = sink.bytes
        _ = try await sink.finish(timing(10, sentences: 3))

        #expect(try await readAll(source) == audio(900))

        try await store.remove(ids: [planned.id])
        await #expect(throws: PieceReadError.removed) { _ = try await source.read(at: 0, maxLength: 10) }
    }

    @Test func removingAStoredPieceReachesTheReadersThatOpenedItByID() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<3))
        let source = try await store.bytes(for: stored.id)
        #expect(try await source.read(at: 0, maxLength: 10).count == 10)

        try await store.remove(ids: [stored.id])

        await #expect(throws: PieceReadError.removed) { _ = try await source.read(at: 0, maxLength: 10) }
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: stored.id) }
    }

    // MARK: - Read failures

    @Test func aMissingFileIsFoundOnReadAndReconciledAway() async throws {
        let store = fixture.store()
        let lost = try await storeComplete(store, plannedPiece(sentences, 0..<3))
        let fine = try await storeComplete(store, plannedPiece(sentences, 3..<6))
        try FileManager.default.removeItem(at: fixture.url(try #require(fixture.index.row(lost.id)).fileName))

        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: lost.id) }

        #expect(fixture.index.rows.map(\.id) == [fine.id])
        #expect(fixture.events(.readFailed) == [StorageDiagnostic(.readFailed, code: Int(ENOENT))])
        #expect(fixture.events(.reconciled) == [StorageDiagnostic(.reconciled, count: 1)])
        let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<6) == [0..<3])
    }

    @Test func aFileOfAnotherSizeIsNotServed() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<3), bytes: audio(1_440))
        let name = try #require(fixture.index.row(stored.id)).fileName
        try audio(700).write(to: fixture.url(name))

        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: stored.id) }

        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func aFileThatCannotBeOpenedKeepsItsRow() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<3))

        fixture.faults.fail(.open, code: EPERM)
        await #expect(throws: PieceReadError.io(code: EPERM)) { _ = try await store.bytes(for: stored.id) }

        // Not being allowed to read (a locked device) is no proof that the audio is gone.
        #expect(fixture.index.rows.map(\.id) == [stored.id])
        #expect(fixture.fileNames.count == 1)
        #expect(fixture.events(.readFailed) == [StorageDiagnostic(.readFailed, code: Int(EPERM))])
        fixture.faults.clear()
        #expect(try await readAll(try await store.bytes(for: stored.id)) == audio(1_440))
    }

    @Test func aReadThatFailsIsReportedAndReconciles() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<3))
        let source = try await store.bytes(for: stored.id)
        // Something the reconciliation has to clean up, to see that it ran.
        try fixture.plant("\(bookA)/0/stray.mp3.partial", audio(64))

        fixture.faults.fail(.read, code: EIO)
        await #expect(throws: PieceReadError.io(code: EIO)) { _ = try await source.read(at: 0, maxLength: 10) }

        #expect(fixture.events(.readFailed) == [StorageDiagnostic(.readFailed, code: Int(EIO))])
        #expect(fixture.fileNames == [fixture.fileName(of: stored.id)])
        fixture.faults.clear()
        #expect(try await source.read(at: 0, maxLength: 10) == audio(1_440).prefix(10))
    }
}
