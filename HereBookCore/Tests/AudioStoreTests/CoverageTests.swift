@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// What stored audio covers, and what a change would invalidate (PLAN 6.2).
@Suite(.timeLimit(.minutes(1)))
struct CoverageTests {
    let fixture = Fixture()

    @Test func onlyCompletePiecesOfTheVoiceAreAudio() async throws {
        let store = fixture.store()
        let sentences = makeSentences(8)
        try await storeComplete(store, plannedPiece(sentences, 0..<3))
        let arriving = try await store.openSink(for: plannedPiece(sentences, 3..<5))
        try await arriving.append(audio(720))
        try await store.recordUnusable(plannedPiece(sentences, 5..<6))
        try await storeComplete(store, plannedPiece(sentences, 6..<8, voice: otherVoice))
        try await storeComplete(store, plannedPiece(sentences, 3..<8, book: bookB))
        try await storeComplete(store, plannedPiece(sentences, 3..<8, chapter: 1))

        let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        let excluded = try await store.excludedSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        let unsettled = await store.unsettledSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)

        #expect(sentences.indices.filter(coverage.isCovered) == [0, 1, 2])
        #expect(coverage.holes(in: 0..<8) == [3..<8])
        #expect(excluded == [5..<6])
        #expect(unsettled == [3..<5])
        #expect(coverage.holes(in: 0..<8, inFlight: unsettled + excluded) == [6..<8])

        let other = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: otherVoice, sentences: sentences)
        #expect(sentences.indices.filter(other.isCovered) == [6, 7])
        #expect(try await store.excludedSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: otherVoice, sentences: sentences) == [])
        #expect(await store.unsettledSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: otherVoice, sentences: sentences) == [])
    }

    @Test func aPiecesRowCarriesWhatTheCoverageMapDoesNot() async throws {
        let store = fixture.store()
        let sentences = makeSentences(4)
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<2), seconds: 10)

        let record = try #require(try await store.record(of: stored.id))

        #expect(record.piece == stored)
        #expect(record.state == .complete)
        #expect(record.speechEnd == 9.5)
        #expect(record.speechLevelDBFS == -21)
        #expect(try await store.record(of: UUID()) == nil)
    }

    @Test func chaptersWithAudioAreListedOnce() async throws {
        let store = fixture.store()
        let sentences = makeSentences(8)
        try await storeComplete(store, plannedPiece(sentences, 0..<2, chapter: 2))
        try await storeComplete(store, plannedPiece(sentences, 2..<4, chapter: 2))
        try await storeComplete(store, plannedPiece(sentences, 0..<2, chapter: 5, voice: otherVoice))
        try await storeComplete(store, plannedPiece(sentences, 0..<2, book: bookB, chapter: 1))
        // Neither of these is audio.
        _ = try await store.openSink(for: plannedPiece(sentences, 0..<2, chapter: 7))
        try await store.recordUnusable(plannedPiece(sentences, 0..<2, chapter: 8))

        #expect(try await store.chaptersWithAudio() == [
            StoredChapter(bookID: bookB, chapterIndex: 1),
            StoredChapter(bookID: bookA, chapterIndex: 2),
            StoredChapter(bookID: bookA, chapterIndex: 5),
        ])
        #expect(try await store.chaptersWithAudio(bookID: bookA).map(\.chapterIndex) == [2, 5])
    }

    @Test func anUnusableRangeIsFreeAgainOnceItsTextChanged() async throws {
        let store = fixture.store()
        let sentences = makeSentences(4)
        let unusable = plannedPiece(sentences, 1..<3)
        try await store.recordUnusable(unusable)

        let row = try #require(fixture.index.row(unusable.id))
        #expect(row.state == .unusable)
        #expect(row.piece.createdAt == fixture.dates.now())
        #expect(row.piece.byteCount == 0 && row.piece.duration == 0)
        #expect(row.fileName == "\(bookA)/0/\(unusable.id.uuidString.lowercased()).mp3")
        #expect(fixture.fileNames.isEmpty)
        #expect(fixture.events(.pieceUnusable).count == 1)

        #expect(try await store.excludedSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences) == [1..<3])
        let edited = makeSentences(4, rewritten: [2])
        #expect(try await store.excludedSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: edited) == [1..<2])
    }

    @Test func changingTheRequestSizeInvalidatesNoByte() async throws {
        let store = fixture.store()
        let sentences = makeSentences(40)
        // Bought at 50 characters per request: five sentences a piece.
        for planned in PiecePlanner(sentences: sentences, requestSize: 50).plan(hole: 0..<40) {
            let piece = StoredPiece(
                bookID: bookA, chapterIndex: 0, utf16Range: planned.utf16Range, sentences: planned.sentences,
                fingerprint: voice, duration: 0, byteCount: 0, createdAt: .distantPast)
            try await storeComplete(store, piece, bytes: audio(planned.characterCount * 100), seconds: Double(planned.characterCount) * 0.2)
        }
        #expect(fixture.index.rows.count == 8)
        let before = try await store.retentionPieces()

        // Now the setting says 400.
        let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        let planner = PiecePlanner(sentences: sentences, requestSize: 400)
        let toBuy = coverage.holes(in: 0..<40).flatMap { planner.plan(hole: $0) }
        let preview = try await store.invalidationPreview(bookID: bookA, chapterIndex: 0, current: sentences, proposed: sentences)

        #expect(toBuy.isEmpty)
        #expect(abs(coverage.coveredDuration(from: 0) - 80) < 1e-9)
        #expect(preview == .nothing)
        #expect(try await store.removeInvalidated(bookID: bookA, chapterIndex: 0, current: sentences, proposed: sentences) == .nothing)
        #expect(try await store.retentionPieces() == before)
        #expect(before.map(\.byteCount).reduce(0, +) == 40_000)
    }

    @Test func anotherSentenceSplitInvalidatesNoByte() async throws {
        let store = fixture.store()
        let text = "今天早上下了一场很大的雨，街上的行人都撑着伞慢慢地走，店铺门口积了不少水。等到中午雨停了，孩子们跑出来踩水，笑声传得很远。\n傍晚的时候天又阴了下来，远处传来几声闷雷，大家都说夜里还要再下一场。"
        func split(_ splitter: SentenceSplitter) -> [TTSSentence] {
            TTSTextPipeline().prepare(splitter.sentences(in: text), in: text)
        }
        let coarse = split(SentenceSplitter(maxSentenceLength: 150, minFragmentLength: 8))
        let fine = split(SentenceSplitter(maxSentenceLength: 16, minFragmentLength: 4))
        #expect(fine.count > coarse.count)
        try await storeComplete(store, plannedPiece(coarse, 0..<coarse.count), bytes: audio(9_000), seconds: 20)

        let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: fine)
        let preview = try await store.invalidationPreview(bookID: bookA, chapterIndex: 0, current: coarse, proposed: fine)

        #expect(coverage.holes(in: 0..<fine.count) == [])
        #expect(preview.pieceIDs.isEmpty)
        #expect(preview.byteCount == 0)
        #expect(preview.seconds < 1e-9)
    }

    // MARK: - Rule and voice changes

    /// Six sentences; `first` speaks 0-2, `second` 3, `third` 4-5, and another voice has 3.
    private func chapterWithFourPieces(_ store: AudioStore, _ sentences: [TTSSentence]) async throws -> [StoredPiece] {
        let first = try await storeComplete(store, plannedPiece(sentences, 0..<3), bytes: audio(3_000), seconds: 9)
        let second = try await storeComplete(store, plannedPiece(sentences, 3..<4), bytes: audio(1_000), seconds: 4)
        let thirdSink = try await store.openSink(for: plannedPiece(sentences, 4..<6))
        try await thirdSink.append(audio(2_000))
        let third = try await thirdSink.finish(PieceTiming(
            duration: 8,
            sentenceOffsets: [.init(time: 0, confidence: 0.9), .init(time: 5, confidence: 0.9)]))
        let foreign = try await storeComplete(store, plannedPiece(sentences, 3..<4, voice: otherVoice), bytes: audio(1_500), seconds: 5)
        return [first, second, third, foreign]
    }

    private func usableSeconds(_ store: AudioStore, _ sentences: [TTSSentence]) async throws -> TimeInterval {
        var total: TimeInterval = 0
        for fingerprint in [voice, otherVoice] {
            let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: fingerprint, sentences: sentences)
            total += sentences.indices.reduce(0) { $0 + (coverage.duration(ofSentence: $1) ?? 0) }
        }
        return total
    }

    @Test func thePreviewOfARuleChangeEqualsWhatIsThenInvalidated() async throws {
        let store = fixture.store()
        let current = makeSentences(6)
        let proposed = makeSentences(6, rewritten: [3, 5])
        let pieces = try await chapterWithFourPieces(store, current)
        let rowsBefore = fixture.index.rows
        let filesBefore = fixture.fileNames
        let secondsBefore = try await usableSeconds(store, current)

        let preview = try await store.invalidationPreview(bookID: bookA, chapterIndex: 0, current: current, proposed: proposed)

        // Sentence 3 was all of two pieces; sentence 5 is 3 s of a piece that stays.
        #expect(Set(preview.pieceIDs) == [pieces[1].id, pieces[3].id])
        #expect(preview.byteCount == 2_500)
        #expect(abs(preview.seconds - 12) < 1e-9)
        // A preview changes nothing.
        #expect(fixture.index.rows == rowsBefore)
        #expect(fixture.fileNames == filesBefore)

        let removed = try await store.removeInvalidated(bookID: bookA, chapterIndex: 0, current: current, proposed: proposed)

        #expect(removed == preview)
        #expect(Set(fixture.index.rows.map(\.id)) == [pieces[0].id, pieces[2].id])
        #expect(fixture.fileNames.count == 2)
        let bytesBefore = rowsBefore.reduce(0) { $0 + $1.piece.byteCount }
        let bytesAfter = fixture.fileNames.reduce(0) { $0 + (fixture.contents($1)?.count ?? 0) }
        #expect(bytesBefore - bytesAfter == Int(preview.byteCount))
        let secondsAfter = try await usableSeconds(store, proposed)
        #expect(abs((secondsBefore - secondsAfter) - preview.seconds) < 1e-9)
        #expect(fixture.events(.pieceDiscarded).last == StorageDiagnostic(.pieceDiscarded, count: 2, bytes: 2_500))
    }

    /// The facade discards per chapter with audio: a chapter the change does not reach
    /// notes nothing.
    @Test func discardingWhatARuleChangeDoesNotReachNotesNothing() async throws {
        let store = fixture.store()
        let current = makeSentences(6)
        _ = try await chapterWithFourPieces(store, current)

        let removed = try await store.removeInvalidated(bookID: bookA, chapterIndex: 0, current: current, proposed: current)

        #expect(removed == .nothing)
        #expect(fixture.events(.pieceDiscarded).isEmpty)
    }

    @Test func keepingTheOldAudioLeavesEveryRowUntouched() async throws {
        let store = fixture.store()
        let current = makeSentences(6)
        let proposed = makeSentences(6, rewritten: [3, 5])
        _ = try await chapterWithFourPieces(store, current)
        let rowsBefore = fixture.index.rows
        let filesBefore = fixture.fileNames

        // The user looks at the preview and keeps the audio: nothing more is called.
        _ = try await store.invalidationPreview(bookID: bookA, chapterIndex: 0, current: current, proposed: proposed)

        #expect(fixture.index.rows == rowsBefore)
        #expect(fixture.fileNames == filesBefore)
        let underNewRules = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: proposed)
        #expect(underNewRules.holes(in: 0..<6) == [3..<4, 5..<6])
        // And when the rule is taken back, the old audio is valid again.
        let underOldRules = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: current)
        #expect(underOldRules.holes(in: 0..<6) == [])
    }

    @Test func thePreviewOfAVoiceChangeEqualsWhatRemovingTheVoiceRemoves() async throws {
        let store = fixture.store()
        let sentences = makeSentences(8)
        let first = try await storeComplete(store, plannedPiece(sentences, 0..<3), bytes: audio(3_000), seconds: 9)
        let second = try await storeComplete(store, plannedPiece(sentences, 0..<2, book: bookB, chapter: 4), bytes: audio(2_000), seconds: 6)
        let foreign = try await storeComplete(store, plannedPiece(sentences, 3..<4, voice: otherVoice), bytes: audio(1_500), seconds: 5)
        try await store.recordUnusable(plannedPiece(sentences, 4..<5))
        let arrivingPiece = plannedPiece(sentences, 5..<7)
        let arriving = try await store.openSink(for: arrivingPiece)
        try await arriving.append(audio(720))
        let reader = try await store.bytes(for: first.id)

        let preview = try await store.audio(of: voice)

        #expect(Set(preview.pieceIDs) == [first.id, second.id])
        #expect(preview.byteCount == 5_000)
        #expect(preview.seconds == 15)
        #expect(fixture.index.rows.count == 5)

        let removed = try await store.removeVoice(voice)

        #expect(removed == preview)
        // Rows and files went together; the other voice and the arriving response stay.
        #expect(Set(fixture.index.rows.map(\.id)) == [foreign.id, arrivingPiece.id])
        #expect(fixture.fileNames.count == 2)
        await #expect(throws: PieceReadError.removed) { _ = try await reader.read(at: 0, maxLength: 10) }
        try await arriving.append(audio(720))
        #expect(try await arriving.finish(timing(5, sentences: 2)).byteCount == 1_440)
        #expect(try await store.audio(of: otherVoice).pieceIDs == [foreign.id])
    }

    /// design-2 §1.8: coverage keeps the speed (audio at another speed is not played or
    /// counted), while "the audio of this voice" leaves it out.
    @Test func coverageIsPerSpeedAndAVoiceIsEverySpeed() async throws {
        let store = fixture.store()
        let sentences = makeSentences(6)
        let fast = VoiceFingerprint(
            serviceFamily: voice.serviceFamily, voice: voice.voice, outputFormat: voice.outputFormat, serverRate: "1.35")
        let slowPiece = try await storeComplete(store, plannedPiece(sentences, 0..<2))
        let fastPiece = try await storeComplete(store, plannedPiece(sentences, 2..<4, voice: fast))

        let atOne = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        let atFast = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: fast, sentences: sentences)
        #expect(atOne.holes(in: 0..<6) == [2..<6])
        #expect(atFast.holes(in: 0..<6) == [0..<2, 4..<6])
        #expect(Set(try await store.audio(of: voice).pieceIDs) == [slowPiece.id, fastPiece.id])
        #expect(try await store.storedFingerprints(bookID: bookA, chapterIndex: 0) == [voice, fast])
    }
}

