@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// What the store reads from the index for each question: the rows the question needs, in
/// one read, never the whole book or library when a chapter, a voice or a few ids will do.
/// A library with a whole-book download holds thousands of rows, and every read is
/// synchronous SQLite on the store's actor.
@Suite(.timeLimit(.minutes(1)))
struct IndexReadTests {
    let fixture = Fixture()

    /// The index calls made by `body`, in order.
    private func indexCalls(_ body: () async throws -> Void) async rethrows -> [String] {
        let before = fixture.journal.entries.count
        try await body()
        return fixture.journal.entries.dropFirst(before).filter { $0.hasPrefix("index.") }
    }

    @Test func oneReadGivesEveryVoiceItsCoverageAndExclusions() async throws {
        let store = fixture.store()
        let sentences = makeSentences(8)
        try await storeComplete(store, plannedPiece(sentences, 0..<3))
        try await store.recordUnusable(plannedPiece(sentences, 3..<4))
        try await storeComplete(store, plannedPiece(sentences, 4..<6, voice: otherVoice))
        try await store.recordUnusable(plannedPiece(sentences, 6..<8, voice: otherVoice))
        let silent = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunyangNeural", outputFormat: voice.outputFormat)

        var stored: [VoiceFingerprint: StoredVoiceAudio] = [:]
        let calls = try await indexCalls {
            stored = try await store.storedAudio(
                bookID: bookA, chapterIndex: 0, fingerprints: [voice, otherVoice, silent, voice], sentences: sentences)
        }

        #expect(calls == ["index.records"])
        #expect(Set(stored.keys) == [voice, otherVoice, silent])
        #expect(sentences.indices.filter { stored[voice]?.coverage.isCovered($0) == true } == [0, 1, 2])
        #expect(stored[voice]?.excluded == [3..<4])
        #expect(sentences.indices.filter { stored[otherVoice]?.coverage.isCovered($0) == true } == [4, 5])
        #expect(stored[otherVoice]?.excluded == [6..<8])
        #expect(stored[silent]?.coverage.holes(in: 0..<8) == [0..<8])
        #expect(stored[silent]?.excluded == [])
    }

    @Test func storedFingerprintsReadOneChapter() async throws {
        let store = fixture.store()
        let sentences = makeSentences(4)
        try await storeComplete(store, plannedPiece(sentences, 0..<2, voice: otherVoice))
        try await storeComplete(store, plannedPiece(sentences, 2..<4))
        try await storeComplete(store, plannedPiece(sentences, 0..<2, chapter: 1))
        try await store.recordUnusable(plannedPiece(sentences, 0..<1, chapter: 0, voice: voice))

        var found: [VoiceFingerprint] = []
        let calls = try await indexCalls {
            found = try await store.storedFingerprints(bookID: bookA, chapterIndex: 0)
        }

        #expect(calls == ["index.chapterSummaries"])
        #expect(found == [otherVoice, voice])
    }

    @Test func storedPiecesReadTheBooksRowsOfTheVoices() async throws {
        let store = fixture.store()
        let sentences = makeSentences(4)
        let mine = try await storeComplete(store, plannedPiece(sentences, 0..<2))
        try await storeComplete(store, plannedPiece(sentences, 2..<4, voice: otherVoice))
        try await storeComplete(store, plannedPiece(sentences, 0..<2, book: bookB))

        var found: [PieceSummary] = []
        let calls = try await indexCalls {
            found = try await store.storedPieces(bookID: bookA, fingerprints: [voice])
        }

        #expect(calls == ["index.voiceSummaries"])
        #expect(found.map(\.id) == [mine.id])
    }

    @Test func removingIdsReadsTheirRowsOnce() async throws {
        let store = fixture.store()
        let sentences = makeSentences(6)
        var ids: [UUID] = []
        for index in 0..<6 {
            ids.append(try await storeComplete(store, plannedPiece(sentences, index..<index + 1), bytes: audio(1_000)).id)
        }

        var removed = StoredAudioAmount()
        let calls = try await indexCalls {
            removed = try await store.remove(ids: ids + [UUID()])
        }

        #expect(calls == ["index.summariesByID", "index.remove"])
        #expect(Set(removed.pieceIDs) == Set(ids))
        #expect(removed.byteCount == 6_000)
        #expect(fixture.index.rows.isEmpty)
    }

    /// A settled piece is read back without its sentences, and keeps what the row has of its
    /// own: pinned, last played, and the chapter a re-import moved it to while it arrived.
    @Test func settlingReadsBackTheRowsOwnColumnsOnly() async throws {
        let store = fixture.store()
        let sentences = makeSentences(4)
        let planned = plannedPiece(sentences, 0..<2)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))
        try await store.markPlayed([planned.id], behind: .keepAll)
        let played = fixture.dates.now()
        // A re-import moves the row to chapter 3 behind the store's back.
        var moved = try #require(fixture.index.row(planned.id))
        moved.piece.chapterIndex = 3
        fixture.index.dropBehindTheStoresBack(planned.id)
        try fixture.index.insert(moved)

        var stored: StoredPiece?
        let calls = try await indexCalls {
            stored = try await sink.finish(timing(6, sentences: 2))
        }

        #expect(calls == ["index.update", "index.summariesByID"])
        #expect(stored?.isPinned == true)
        #expect(stored?.lastPlayed == played)
        #expect(stored?.chapterIndex == 3)
        #expect(stored?.sentences == planned.sentences)
        #expect(stored == fixture.index.row(planned.id)?.piece)
    }

    /// At launch retention takes the rows the reconciliation read: the library is read once.
    @Test func retentionAtLaunchTakesTheReconciledRows() async throws {
        let sentences = makeSentences(6)
        var ids: [UUID] = []
        do {
            let first = fixture.store()
            for index in 0..<6 {
                ids.append(try await storeOne(first, sentences, index))
                fixture.dates.advance(by: 60)
            }
            let leftover = try await first.openSink(for: plannedPiece(sentences, 0..<6, book: bookB))
            try await leftover.append(audio(900))
        }
        // The file of one piece is gone: reconciliation removes its row.
        let lost = try #require(fixture.index.row(ids[5]))
        try FileManager.default.removeItem(at: fixture.url(lost.fileName))

        let store = fixture.store()
        let reconciliation = try await store.reconcile()
        // The settled complete rows that are left, as retention would read them.
        #expect(reconciliation.stored.map(\.id) == Array(ids[0..<5]))
        #expect(reconciliation.stored.map(\.id) == (try await store.retentionPieces().map(\.id)))

        let policy = BufferPolicy(settings: BufferSettings(
            aheadMinutes: 0, behind: .audioMinutes(0), sizeCapBytes: 0, resumeReserveSeconds: 0))
        var evicted = StoredAudioAmount()
        let calls = try await indexCalls {
            evicted = try await store.applyRetention(
                policy, resumePositions: [:], reconciled: reconciliation.stored)
        }

        #expect(calls == ["index.remove"])
        #expect(Set(evicted.pieceIDs) == Set(ids[0..<5]))
    }

    /// One complete piece of 1,000 bytes for `sentences[index]`.
    private func storeOne(_ store: AudioStore, _ sentences: [TTSSentence], _ index: Int) async throws -> UUID {
        try await storeComplete(store, plannedPiece(sentences, index..<index + 1), bytes: audio(1_000)).id
    }
}
