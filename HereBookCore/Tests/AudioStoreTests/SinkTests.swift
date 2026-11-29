@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// The write path of one response: open, append, seal, and the two endings (`PieceSink`).
@Suite(.timeLimit(.minutes(1)))
struct SinkTests {
    let fixture = Fixture()
    let sentences = makeSentences(6)

    // MARK: - Opening

    @Test func openingInsertsAPartialRowAndCreatesThePartialFile() async throws {
        let store = fixture.store()
        var planned = plannedPiece(sentences, 0..<3)
        planned.duration = 99
        planned.byteCount = 7
        let sink = try await store.openSink(for: planned)

        let row = try #require(fixture.index.row(planned.id))
        #expect(sink.pieceID == planned.id)
        #expect(row.state == .partial)
        #expect(row.piece.sentences == planned.sentences)
        #expect(row.piece.duration == 0)
        #expect(row.piece.byteCount == 0)
        #expect(row.piece.createdAt == fixture.dates.now())
        #expect(row.fileName == "\(bookA)/0/\(planned.id.uuidString.lowercased()).mp3")
        #expect(fixture.fileNames == [row.fileName + ".partial"])
        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 0, hasEnded: false))
        // Row first: an id the index already has must not reach the file of its piece.
        #expect(fixture.journal.only("index.insert", "file.create") == ["index.insert", "file.create"])
    }

    @Test func aSinkThatCannotBeOpenedLeavesNoRowAndNoFile() async throws {
        let store = fixture.store()

        fixture.faults.fail(.create, code: ENOSPC)
        await #expect(throws: PieceWriteError.io(code: ENOSPC)) {
            _ = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        }
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
        #expect(fixture.events(.writeFailed).map(\.code) == [Int(ENOSPC)])

        fixture.faults.clear()
        fixture.faults.fail(.makeDirectory, code: EACCES)
        await #expect(throws: PieceWriteError.io(code: EACCES)) {
            _ = try await fixture.store().openSink(for: plannedPiece(sentences, 0..<3))
        }
        #expect(fixture.journal.count("index.insert") == 1)

        fixture.faults.clear()
        fixture.index.fail(.insert)
        await #expect(throws: PieceWriteError.index) {
            _ = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        }
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func anIDThatIsBeingWrittenCannotBeOpenedAgain() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(720))

        await #expect(throws: PieceWriteError.index) { _ = try await store.openSink(for: planned) }

        try await sink.append(audio(720, seed: 9))
        #expect(try await sink.bytes.read(at: 0, maxLength: 4_000) == audio(720) + audio(720, seed: 9))
        #expect(fixture.index.rows.count == 1)
    }

    // MARK: - Finishing

    @Test func finishSyncsRenamesAndThenCompletesTheRow() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_000))
        try await sink.append(audio(440, seed: 5))
        let pieceTiming = timing(12.5, sentences: 3)

        let stored = try await sink.finish(pieceTiming)

        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .complete)
        #expect(row.piece == stored)
        #expect(stored.byteCount == 1_440)
        #expect(stored.duration == 12.5)
        #expect(stored.sentenceOffsets == pieceTiming.sentenceOffsets)
        #expect(row.speechStart == 0.13)
        #expect(row.speechEnd == 12.0)
        #expect(row.speechLevelDBFS == -21)
        #expect(fixture.fileNames == [row.fileName])
        #expect(fixture.contents(row.fileName) == audio(1_000) + audio(440, seed: 5))
        #expect(fixture.journal.only("file.sync", "file.rename", "index.update") == ["file.sync", "file.rename", "index.update"])
        #expect(fixture.events(.pieceStored) == [StorageDiagnostic(.pieceStored, bytes: 1_440)])
    }

    @Test func sealEndsTheBytesWithoutSettlingThePiece() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))

        await sink.seal()
        await sink.seal()

        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 1_440, hasEnded: true))
        // A reader reaches the end after the seal and before the piece is settled.
        #expect(try await readAll(sink.bytes) == audio(1_440))
        #expect(try await sink.bytes.read(at: 1_440, maxLength: 100).isEmpty)
        #expect(try await sink.bytes.read(at: 9_999, maxLength: 100).isEmpty)
        #expect(fixture.index.row(planned.id)?.state == .partial)
        #expect(fixture.fileNames == [fixture.fileName(of: planned.id) + ".partial"])
        await #expect(throws: PieceWriteError.closed) { try await sink.append(audio(10)) }

        let stored = try await sink.finish(timing(10, sentences: 3))
        #expect(stored.byteCount == 1_440)
        await sink.seal()
        #expect(fixture.index.row(planned.id)?.state == .complete)
    }

    @Test func finishSealsWhenNobodyDid() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        try await sink.append(audio(1_440))
        let source = sink.bytes
        let reader = Task { try await source.read(at: 1_440, maxLength: 100) }
        await settle()

        _ = try await sink.finish(timing(10, sentences: 3))

        #expect(try await reader.value.isEmpty)
    }

    @Test func anEndedSinkIsClosed() async throws {
        let store = fixture.store()
        let finished = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        try await finished.append(audio(1_440))
        _ = try await finished.finish(timing(10, sentences: 3))
        let failed = try await store.openSink(for: plannedPiece(sentences, 3..<6))
        try await failed.append(audio(1_440))
        try await failed.fail(keeping: nil)

        for sink in [finished, failed] {
            await #expect(throws: PieceWriteError.closed) { try await sink.append(audio(10)) }
            await #expect(throws: PieceWriteError.closed) { _ = try await sink.finish(timing(10, sentences: 3)) }
            await #expect(throws: PieceWriteError.closed) { try await sink.fail(keeping: nil) }
        }
        #expect(fixture.index.rows.map(\.state) == [.complete])
    }

    @Test func aResponseWithoutAByteCannotBeFinished() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)

        await #expect(throws: PieceWriteError.invalidSalvage) { _ = try await sink.finish(timing(10, sentences: 3)) }

        #expect(fixture.index.row(planned.id)?.state == .partial)
        try await sink.fail(keeping: nil)
        #expect(fixture.index.rows.isEmpty)
    }

    @Test func pinningAndPlayingWhileTheResponseArrivesSurviveFinish() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))

        try await store.setPinned(true, ids: [planned.id])
        fixture.dates.advance(by: 30)
        let played = fixture.dates.now()
        try await store.markPlayed([planned.id], behind: .audioMinutes(15))
        fixture.dates.advance(by: 30)

        let stored = try await sink.finish(timing(10, sentences: 3))

        #expect(stored.isPinned)
        #expect(stored.lastPlayed == played)
        #expect(fixture.index.row(planned.id)?.piece.isPinned == true)
        #expect(fixture.index.row(planned.id)?.piece.lastPlayed == played)
    }

    @Test func theSinkIgnoresTheCancellationOfItsCaller() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)

        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await sink.append(audio(1_440))
            await sink.seal()
            return try await sink.finish(timing(10, sentences: 3))
        }

        #expect(try await caller.value.byteCount == 1_440)
        #expect(fixture.index.row(planned.id)?.state == .complete)
    }

    // MARK: - Index trouble

    @Test func anIndexThatRefusesLeavesThePiecePartialAndTheCallRepeatable() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))

        fixture.index.fail(.update)
        await #expect(throws: PieceWriteError.index) { _ = try await sink.finish(timing(10, sentences: 3)) }

        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .partial)
        #expect(fixture.fileNames == [row.fileName])
        #expect(try await readAll(sink.bytes) == audio(1_440))

        fixture.index.heal()
        let stored = try await sink.finish(timing(10, sentences: 3))

        #expect(stored.byteCount == 1_440)
        #expect(fixture.index.row(planned.id)?.state == .complete)
        // The rename was done by the first call and is not repeated.
        #expect(fixture.journal.count("file.rename") == 1)
        #expect(fixture.fileNames == [row.fileName])
    }

    @Test func anIndexThatCannotSayWhetherTheRowExistsDoesNotCostTheAudio() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))

        fixture.index.fail(.update, .record)
        await #expect(throws: PieceWriteError.index) { _ = try await sink.finish(timing(10, sentences: 3)) }

        #expect(fixture.fileNames.count == 1)
        fixture.index.heal()
        #expect(try await sink.finish(timing(10, sentences: 3)).byteCount == 1_440)
    }

    @Test func finishingAfterTheRowVanishedRemovesTheFileAndCloses() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))
        let source = sink.bytes

        fixture.index.dropBehindTheStoresBack(planned.id)
        await #expect(throws: PieceWriteError.closed) { _ = try await sink.finish(timing(10, sentences: 3)) }

        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
        await #expect(throws: PieceReadError.removed) { _ = try await source.read(at: 0, maxLength: 100) }
        await #expect(throws: PieceWriteError.closed) { _ = try await sink.finish(timing(10, sentences: 3)) }
        await #expect(throws: PieceWriteError.closed) { try await sink.fail(keeping: nil) }
    }

    // MARK: - Failing

    @Test func aSalvageCutsTheFileAndShrinksThePiece() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(3_000))
        let source = sink.bytes
        let early = try await source.read(at: 0, maxLength: 700)

        let kept = try #require(try await sink.fail(keeping: salvage(planned, keeping: 2, byteCount: 1_440, seconds: 6)))

        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .complete)
        #expect(row.piece == kept)
        #expect(kept.sentences == Array(planned.sentences.prefix(2)))
        #expect(kept.utf16Range == 0..<20)
        #expect(kept.byteCount == 1_440)
        #expect(kept.duration == 6)
        #expect(kept.sentenceOffsets?.count == 2)
        #expect(fixture.fileNames == [row.fileName])
        #expect(fixture.contents(row.fileName) == audio(3_000).prefix(1_440))
        // Bytes that were returned never change; a reader past the cut sees the end.
        #expect(try await source.read(at: 0, maxLength: 700) == early)
        #expect(try await source.read(at: 1_440, maxLength: 100).isEmpty)
        #expect(try await source.read(at: 2_000, maxLength: 100).isEmpty)
        #expect(await source.progress() == PieceByteProgress(availableBytes: 1_440, hasEnded: true))
        #expect(fixture.journal.only("file.truncate", "file.sync", "file.rename", "index.update")
            == ["file.truncate", "file.sync", "file.rename", "index.update"])
        #expect(fixture.events(.pieceSalvaged) == [StorageDiagnostic(.pieceSalvaged, bytes: 1_440)])
    }

    @Test func aSalvageThatKeepsTooMuchOrNothingIsRefused() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(3_000))

        await #expect(throws: PieceWriteError.invalidSalvage) {
            try await sink.fail(keeping: salvage(planned, keeping: 2, byteCount: 3_001, seconds: 6))
        }
        await #expect(throws: PieceWriteError.invalidSalvage) {
            try await sink.fail(keeping: salvage(planned, keeping: 0, byteCount: 1_440, seconds: 6))
        }
        await #expect(throws: PieceWriteError.invalidSalvage) {
            try await sink.fail(keeping: salvage(planned, keeping: 2, byteCount: 0, seconds: 0))
        }

        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .partial)
        #expect(fixture.contents(row.fileName + ".partial") == audio(3_000))

        let kept = try await sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 3_000, seconds: 12))
        #expect(kept?.byteCount == 3_000)
    }

    @Test func failingWithNothingKeptRemovesTheRowAndThenTheFile() async throws {
        let store = fixture.store()
        let sink = try await store.openSink(for: plannedPiece(sentences, 0..<3))
        try await sink.append(audio(1_440))

        let kept = try await sink.fail(keeping: nil)

        #expect(kept == nil)
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
        #expect(fixture.journal.only("index.remove", "file.unlink") == ["index.remove", "file.unlink"])
        #expect(fixture.events(.pieceDiscarded) == [StorageDiagnostic(.pieceDiscarded, bytes: 1_440)])
    }

    @Test func failingWhenTheIndexRefusesKeepsThePieceAndCanBeRepeated() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))

        fixture.index.fail(.remove)
        await #expect(throws: PieceWriteError.index) { try await sink.fail(keeping: nil) }
        #expect(fixture.index.row(planned.id)?.state == .partial)
        #expect(fixture.fileNames.count == 1)
        // The attempt sealed the sink, as every ending does.
        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 1_440, hasEnded: true))
        await #expect(throws: PieceWriteError.closed) { try await sink.append(audio(10)) }

        fixture.index.heal()
        try await sink.fail(keeping: nil)
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    // MARK: - A full disk

    @Test func aFullDiskSurfacesAsAnErrorAndLeavesNoRow() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(720))

        fixture.faults.fail(.write, code: ENOSPC)
        await #expect(throws: PieceWriteError.io(code: ENOSPC)) { try await sink.append(audio(720, seed: 1)) }
        fixture.faults.clear()

        // What follows a gap is not audio: the sink takes no more, and cannot be finished.
        await #expect(throws: PieceWriteError.io(code: ENOSPC)) { try await sink.append(audio(720, seed: 2)) }
        await #expect(throws: PieceWriteError.io(code: ENOSPC)) { _ = try await sink.finish(timing(10, sentences: 3)) }
        #expect(fixture.index.row(planned.id)?.state == .partial)
        #expect(fixture.events(.writeFailed) == [StorageDiagnostic(.writeFailed, code: Int(ENOSPC))])
        #expect(try await sink.bytes.read(at: 0, maxLength: 4_000) == audio(720))

        try await sink.fail(keeping: nil)
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func whatArrivedBeforeAWriteFailedCanStillBeSalvaged() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(2_000))
        fixture.faults.fail(.write, code: EIO)
        await #expect(throws: PieceWriteError.io(code: EIO)) { try await sink.append(audio(720)) }
        fixture.faults.clear()

        let kept = try await sink.fail(keeping: salvage(planned, keeping: 1, byteCount: 1_440, seconds: 4))

        #expect(kept?.byteCount == 1_440)
        #expect(fixture.contents(fixture.fileName(of: planned.id)) == audio(2_000).prefix(1_440))
    }

    @Test func aFileThatCannotBeSyncedIsNotIndexedAsAudio() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))

        fixture.faults.fail(.sync, code: EIO)
        await #expect(throws: PieceWriteError.io(code: EIO)) { _ = try await sink.finish(timing(10, sentences: 3)) }
        #expect(fixture.index.row(planned.id)?.state == .partial)
        #expect(fixture.journal.count("file.rename") == 0)

        fixture.faults.clear()
        #expect(try await sink.finish(timing(10, sentences: 3)).byteCount == 1_440)
    }

    // MARK: - Several writers

    @Test func twoWritersForOverlappingRangesDoNotDisturbEachOther() async throws {
        let store = fixture.store()
        let first = plannedPiece(sentences, 0..<4)
        let second = plannedPiece(sentences, 2..<6)
        let firstSink = try await store.openSink(for: first)
        let secondSink = try await store.openSink(for: second)

        // Both ranges count as covered for every planner while they arrive.
        #expect(await store.unsettledSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences) == [0..<6])

        for part in 0..<4 {
            try await firstSink.append(audio(360, seed: part))
            try await secondSink.append(audio(500, seed: 100 + part))
        }
        _ = try await firstSink.finish(timing(8, sentences: 4))

        let partway = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        let arriving = await store.unsettledSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(partway.holes(in: 0..<6) == [4..<6])
        #expect(arriving == [2..<6])
        #expect(partway.holes(in: 0..<6, inFlight: arriving) == [])

        _ = try await secondSink.finish(timing(8, sentences: 4))

        let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<6) == [])
        #expect(Set(coverage.pieces.map(\.id)) == [first.id, second.id])
        #expect(await store.unsettledSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences) == [])
        let firstName = try #require(fixture.index.row(first.id)).fileName
        let secondName = try #require(fixture.index.row(second.id)).fileName
        #expect(fixture.contents(firstName) == (0..<4).reduce(Data()) { $0 + audio(360, seed: $1) })
        #expect(fixture.contents(secondName) == (0..<4).reduce(Data()) { $0 + audio(500, seed: 100 + $1) })
    }

    // MARK: - Names

    @Test func fileNamesNeverContainBookText() async throws {
        let store = fixture.store()
        // A book whose id is its title, and a chapter whose sentences are prose.
        let titled = "The Winter Road / ../Part One"
        let prose = [
            TTSSentence(sentence: Sentence(range: 0..<24, paragraphIndex: 0), ttsText: "The road was white by noon."),
            TTSSentence(sentence: Sentence(range: 24..<50, paragraphIndex: 0), ttsText: "Nobody had walked on it yet."),
        ]
        let arriving = try await store.openSink(for: plannedPiece(prose, 0..<2, book: titled, chapter: 12))
        try await arriving.append(audio(720))
        try await storeComplete(store, plannedPiece(prose, 0..<1, book: titled, chapter: 12))
        try await storeComplete(store, plannedPiece(prose, 0..<2, book: bookA, chapter: 3))

        let names = fixture.fileNames
        let uuid = "[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"
        #expect(names.count == 3)
        #expect(names.count { $0.wholeMatch(of: try! Regex("x[0-9a-f]{32}/12/\(uuid)\\.mp3(\\.partial)?")) != nil } == 2)
        #expect(names.count { $0.wholeMatch(of: try! Regex("\(bookA)/3/\(uuid)\\.mp3")) != nil } == 1)
        #expect(fixture.index.rows.allSatisfy { !$0.fileName.contains("Winter") && !$0.fileName.contains("..") })
    }

    @Test func aBookHasOneDirectoryHoweverItsIDIsSpelled() async throws {
        let store = fixture.store()
        let spelledUpperCase = bookA.uppercased()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<3, book: spelledUpperCase))

        // The row keeps the id as given; the directory is the id in lower case.
        #expect(fixture.index.row(stored.id)?.piece.bookID == spelledUpperCase)
        #expect(fixture.fileNames == ["\(bookA)/0/\(stored.id.uuidString.lowercased()).mp3"])
        // What a listing returns is what the row says, so reconciliation keeps the file.
        #expect(try await fixture.store().reconcile().removedFiles == 0)
        #expect(fixture.fileNames.count == 1)

        try await store.removeBook(spelledUpperCase)
        #expect(fixture.fileNames.isEmpty)
        #expect(!fixture.exists(bookA))
    }

    @Test func theRootIsKeptOutOfBackups() async throws {
        let store = fixture.store()
        try await storeComplete(store, plannedPiece(sentences, 0..<3))

        let values = try fixture.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }
}
