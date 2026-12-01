@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// What retention removes, in which order, and everything it must spare (PLAN 6.3).
///
/// Every piece here is one sentence of 10 units, 5 minutes of audio and 1,000 bytes, so a
/// position of `utf16Offset` 10 × n has n pieces behind it.
@Suite(.timeLimit(.minutes(1)))
struct RetentionTests {
    let fixture = Fixture()
    let sentences = makeSentences(12)

    /// One piece per sentence of `range`, made a minute apart, oldest first.
    private func storePieces(
        _ store: AudioStore, _ range: Range<Int>, book: String = bookA, chapter: Int = 0, isPinned: Bool = false
    ) async throws -> [UUID] {
        var ids: [UUID] = []
        for index in range {
            let planned = plannedPiece(sentences, index..<index + 1, book: book, chapter: chapter, isPinned: isPinned)
            try await storeComplete(store, planned, bytes: audio(1_000, seed: index), seconds: 300)
            ids.append(planned.id)
            fixture.dates.advance(by: 60)
        }
        return ids
    }

    private func policy(
        behind: BufferSettings.Behind = .keepAll, cap: Int64 = 1_000_000, reserve: TimeInterval = 180, aheadMinutes: Int = 10
    ) -> BufferPolicy {
        BufferPolicy(settings: BufferSettings(
            aheadMinutes: aheadMinutes, behind: behind, sizeCapBytes: cap, resumeReserveSeconds: reserve))
    }

    private func position(_ sentence: Int, chapter: Int = 0) -> TextPosition {
        TextPosition(chapterIndex: chapter, utf16Offset: sentence * 10)
    }

    private var storedIDs: Set<UUID> { Set(fixture.index.rows.map(\.id)) }

    // MARK: - Behind the playhead

    @Test(arguments: [(0, 7), (5, 6), (15, 4), (30, 1)])
    func theBehindSettingKeepsThatManyMinutesBehindThePlayhead(minutes: Int, evictedCount: Int) async throws {
        let store = fixture.store()
        let ids = try await storePieces(store, 0..<8)

        let evicted = try await store.applyRetention(
            policy(behind: .audioMinutes(minutes)), resumePositions: [bookA: position(7)], playingBookID: bookA)

        // Seven pieces are behind the position; the nearest are kept.
        #expect(evicted.pieceIDs == Array(ids[0..<evictedCount].reversed()))
        #expect(evicted.byteCount == Int64(evictedCount) * 1_000)
        #expect(evicted.seconds == Double(evictedCount) * 300)
        #expect(storedIDs == Set(ids[evictedCount...]))
        #expect(fixture.fileNames.count == 8 - evictedCount)
        #expect(fixture.events(.evicted) == [StorageDiagnostic(.evicted, count: evictedCount, bytes: Int64(evictedCount) * 1_000)])
    }

    @Test func thisChapterKeepsTheChapterOfThePlayhead() async throws {
        let store = fixture.store()
        let earlier = try await storePieces(store, 0..<2, chapter: 0)
        let current = try await storePieces(store, 0..<4, chapter: 1)

        let evicted = try await store.applyRetention(
            policy(behind: .chapter), resumePositions: [bookA: position(3, chapter: 1)])

        #expect(Set(evicted.pieceIDs) == Set(earlier))
        #expect(storedIDs == Set(current))
    }

    @Test func keepEverythingEvictsNothingBehindAndPinsWhatWasHeard() async throws {
        let store = fixture.store()
        let ids = try await storePieces(store, 0..<6)

        #expect(try await store.applyRetention(policy(behind: .keepAll), resumePositions: [bookA: position(5)]) == .nothing)

        // Heard under "keep everything": pinned, so the size cap spares it as well.
        try await store.markPlayed(Array(ids[0..<2]), behind: .keepAll)
        // Heard under another setting: only its time is noted.
        try await store.markPlayed([ids[2]], behind: .audioMinutes(15))
        #expect(fixture.index.rows.filter(\.piece.isPinned).map(\.id) == Array(ids[0..<2]))
        #expect(fixture.index.row(ids[2])?.piece.lastPlayed == fixture.dates.now())

        let evicted = try await store.applyRetention(policy(behind: .keepAll, cap: 0), resumePositions: [bookA: position(5)])

        #expect(Set(evicted.pieceIDs) == Set(ids[2..<5]))
        #expect(storedIDs == [ids[0], ids[1], ids[5]])
    }

    // MARK: - Exemptions

    @Test func pinnedAudioIsNeverEvicted() async throws {
        let store = fixture.store()
        let pinned = try await storePieces(store, 0..<3, isPinned: true)
        let loose = try await storePieces(store, 3..<6)
        let harshest = policy(behind: .audioMinutes(0), cap: 0, reserve: 0)

        let evicted = try await store.applyRetention(harshest, resumePositions: [bookA: position(6)])

        #expect(Set(evicted.pieceIDs) == Set(loose))
        #expect(storedIDs == Set(pinned))

        try await store.setPinned(false, ids: [pinned[0]])
        #expect(try await store.applyRetention(harshest, resumePositions: [bookA: position(6)]).pieceIDs == [pinned[0]])
        #expect(storedIDs == Set(pinned[1...]))
    }

    @Test func theResumeReserveOfEveryRecentBookIsNeverEvicted() async throws {
        let store = fixture.store()
        let listening = try await storePieces(store, 0..<5, book: bookA)
        let recent = try await storePieces(store, 0..<5, book: bookB)
        let forgotten = try await storePieces(store, 0..<2, book: "a book nobody resumes")

        // Three minutes from each resume position: the piece the position is in.
        let evicted = try await store.applyRetention(
            policy(behind: .audioMinutes(0), cap: 0, reserve: 180),
            resumePositions: [bookA: position(2), bookB: position(4)])

        #expect(storedIDs == [listening[2], recent[4]])
        #expect(evicted.pieceIDs.count == 10)
        #expect(Set(evicted.pieceIDs).isSuperset(of: forgotten))
    }

    @Test func aLongerReserveSparesMorePieces() async throws {
        let store = fixture.store()
        let ids = try await storePieces(store, 0..<6)

        try await store.applyRetention(
            policy(behind: .audioMinutes(0), cap: 0, reserve: 700), resumePositions: [bookA: position(1)])

        // 0 s, 300 s and 600 s from the position are inside 700 s.
        #expect(storedIDs == Set(ids[1...3]))
    }

    @Test func thePlayingBookKeepsWhatItStillWantsAhead() async throws {
        _ = try await storePieces(fixture.store(), 0..<6)
        let tight = policy(behind: .keepAll, cap: 0, reserve: 0, aheadMinutes: 20)

        // Not playing: with no reserve the cap takes everything.
        let idle = fixture.store()
        #expect(try await idle.applyRetention(tight, resumePositions: [bookA: position(0)]).pieceIDs.count == 6)

        let again = try await storePieces(fixture.store(), 0..<6)
        // Playing with 20 minutes ahead wanted: the first four pieces (0...900 s) stay,
        // and what goes is the audio farthest from the position first.
        let evicted = try await fixture.store().applyRetention(tight, resumePositions: [bookA: position(0)], playingBookID: bookA)
        #expect(evicted.pieceIDs == [again[5], again[4]])
        #expect(storedIDs == Set(again[0..<4]))
    }

    // MARK: - The size cap

    @Test func theSizeCapEvictsTheLeastRecentlyPlayedFirst() async throws {
        let store = fixture.store()
        // No resume position: only the cap applies. Made in order 0...4.
        let ids = try await storePieces(store, 0..<5)
        try await store.markPlayed([ids[2]], behind: .audioMinutes(15))
        fixture.dates.advance(by: 60)
        try await store.markPlayed([ids[0]], behind: .audioMinutes(15))

        // 5,000 bytes stored, 2,500 allowed: three must go. Never-played pieces count from
        // their creation, so the order is 1, 3, 4, then the played ones 2 and 0.
        let evicted = try await store.applyRetention(policy(cap: 2_500), resumePositions: [:])

        #expect(evicted.pieceIDs == [ids[1], ids[3], ids[4]])
        #expect(storedIDs == [ids[0], ids[2]])
        #expect(try await store.applyRetention(policy(cap: 2_500), resumePositions: [:]) == .nothing)
    }

    @Test func pinnedAudioDoesNotCountAgainstTheCap() async throws {
        let store = fixture.store()
        let pinned = try await storePieces(store, 0..<4, isPinned: true)
        let loose = try await storePieces(store, 4..<6)

        // 4,000 pinned bytes and 2,000 unpinned ones under a cap of 2,000: nothing goes.
        #expect(try await store.applyRetention(policy(cap: 2_000), resumePositions: [:]) == .nothing)
        #expect(try await store.applyRetention(policy(cap: 1_500), resumePositions: [:]).pieceIDs == [loose[0]])
        #expect(storedIDs == Set(pinned + [loose[1]]))
    }

    @Test func onlySettledAudioIsSubjectToRetention() async throws {
        let store = fixture.store()
        let stored = try await storePieces(store, 0..<1)
        let arrivingPiece = plannedPiece(sentences, 1..<2)
        let arriving = try await store.openSink(for: arrivingPiece)
        try await arriving.append(audio(5_000))
        let unusable = plannedPiece(sentences, 2..<3)
        try await store.recordUnusable(unusable)

        let evicted = try await store.applyRetention(policy(behind: .audioMinutes(0), cap: 0, reserve: 0), resumePositions: [bookA: position(9)])

        #expect(evicted.pieceIDs == stored)
        #expect(storedIDs == [arrivingPiece.id, unusable.id])
        #expect(try await arriving.finish(timing(300, sentences: 1)).byteCount == 5_000)
    }

    @Test func evictionRemovesRowsBeforeFilesAndReachesReaders() async throws {
        let store = fixture.store()
        let ids = try await storePieces(store, 0..<3)
        let reader = try await store.bytes(for: ids[0])
        let before = fixture.journal.entries.count

        try await store.applyRetention(policy(cap: 0), resumePositions: [:])

        let steps = fixture.journal.entries.dropFirst(before).filter { $0 == "index.remove" || $0 == "file.unlink" }
        // One transaction for the rows, then the files (two names are tried per piece).
        #expect(steps.first == "index.remove")
        #expect(steps.count { $0 == "index.remove" } == 1)
        #expect(steps.count { $0 == "file.unlink" } == 6)
        #expect(fixture.fileNames.isEmpty)
        await #expect(throws: PieceReadError.removed) { _ = try await reader.read(at: 0, maxLength: 10) }
    }

    @Test func nothingIsEvictedWhenTheIndexRefuses() async throws {
        let store = fixture.store()
        _ = try await storePieces(store, 0..<3)

        fixture.index.fail(.remove)
        await #expect(throws: AudioStoreError.index) { try await store.applyRetention(policy(cap: 0), resumePositions: [:]) }

        #expect(fixture.fileNames.count == 3)
        #expect(fixture.events(.evicted).isEmpty)
    }

    // MARK: - Figures and flags

    @Test func theStorageSummaryCountsSettledAudioPerBook() async throws {
        let store = fixture.store()
        _ = try await storePieces(store, 0..<3, book: bookA)
        _ = try await storePieces(store, 3..<5, book: bookA, isPinned: true)
        _ = try await storePieces(store, 0..<1, book: bookB)
        let arriving = try await store.openSink(for: plannedPiece(sentences, 6..<7, book: bookB))
        try await arriving.append(audio(700))
        try await store.recordUnusable(plannedPiece(sentences, 7..<8, book: bookB))

        let library = try await store.storageSummary()

        #expect(library == [
            BookAudioSummary(bookID: bookB, pieceCount: 1, byteCount: 1_000, seconds: 300, pinnedByteCount: 0, pinnedSeconds: 0),
            BookAudioSummary(bookID: bookA, pieceCount: 5, byteCount: 5_000, seconds: 1_500, pinnedByteCount: 2_000, pinnedSeconds: 600),
        ])
        #expect(try await store.storageSummary(bookID: bookA) == [library[1]])
        #expect(try await store.storageSummary(bookID: "no such book") == [])
    }

    @Test func keepEverythingPinsWhatIsHeardWhileItIsStillArriving() async throws {
        let store = fixture.store()
        let stored = try await storePieces(store, 0..<2)
        let other = try await storePieces(store, 0..<1, book: bookB)
        let arrivingPiece = plannedPiece(sentences, 2..<3)
        let arriving = try await store.openSink(for: arrivingPiece)
        try await arriving.append(audio(700))

        try await store.markPlayed(stored + [arrivingPiece.id], behind: .keepAll)
        let finished = try await arriving.finish(timing(300, sentences: 1))

        #expect(finished.isPinned)
        #expect(Set(fixture.index.rows.filter(\.piece.isPinned).map(\.id)) == Set(stored + [arrivingPiece.id]))
        #expect(fixture.index.row(other[0])?.piece.isPinned == false)
    }

    @Test func aPieceAskedToBePinnedIsStoredPinned() async throws {
        let store = fixture.store()
        let ids = try await storePieces(store, 0..<2, isPinned: true)

        #expect(fixture.index.rows.map(\.piece.isPinned) == [true, true])
        #expect(try await store.applyRetention(policy(cap: 0), resumePositions: [:]) == .nothing)
        #expect(storedIDs == Set(ids))
    }

    // MARK: - Speed as synthesis and downloads (design-2 §1.8, design-3 §7.2, §7.6)

    /// The same voice made at 1.2x.
    private let fastVoice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3",
        serverRate: "1.20")

    private func storePieces(_ store: AudioStore, _ range: Range<Int>, voice fingerprint: VoiceFingerprint) async throws -> [UUID] {
        var ids: [UUID] = []
        for index in range {
            let planned = plannedPiece(sentences, index..<index + 1, voice: fingerprint)
            try await storeComplete(store, planned, bytes: audio(1_000, seed: index), seconds: 300)
            ids.append(planned.id)
            fixture.dates.advance(by: 60)
        }
        return ids
    }

    private func hold(_ range: Range<Int>, voices: Set<VoiceFingerprint>? = nil, book: String = bookA) -> DownloadHold {
        DownloadHold(bookID: book, fingerprints: voices ?? [voice], start: position(range.lowerBound), end: position(range.upperBound))
    }

    @Test func heldAudioIsNeverEvicted() async throws {
        let store = fixture.store()
        let ids = try await storePieces(store, 0..<6)
        let harshest = policy(behind: .audioMinutes(0), cap: 0, reserve: 0)

        let evicted = try await store.applyRetention(harshest, resumePositions: [bookA: position(6)], holds: [hold(0..<3)])

        #expect(Set(evicted.pieceIDs) == Set(ids[3...]))
        #expect(storedIDs == Set(ids[0..<3]))
        // Without the hold they go too.
        #expect(Set(try await store.applyRetention(harshest, resumePositions: [:]).pieceIDs) == Set(ids[0..<3]))
    }

    @Test func supersededSpeedsAreEvictedFirstAndUnreserved() async throws {
        let store = fixture.store()
        let old = try await storePieces(store, 0..<3, voice: fastVoice)
        let current = try await storePieces(store, 0..<3, voice: voice)
        // 6,000 bytes under a 3,000 cap; the playing book wants 20 minutes ahead (4 pieces).
        let evicted = try await store.applyRetention(
            policy(cap: 3_000, aheadMinutes: 20), resumePositions: [bookA: position(0)], playingBookID: bookA,
            currentFingerprints: [voice])
        #expect(evicted.pieceIDs == old)
        #expect(storedIDs == Set(current))
    }

    @Test func removingAVoiceRemovesEverySpeedButNotWhatADownloadHolds() async throws {
        let store = fixture.store()
        let slow = try await storePieces(store, 0..<3, voice: voice)
        let fast = try await storePieces(store, 3..<6, voice: fastVoice)
        let other = try await storePieces(store, 0..<1, voice: otherVoice)
        let download = hold(3..<5, voices: [fastVoice])

        let preview = try await store.audio(of: voice, holds: [download])
        #expect(Set(preview.pieceIDs) == Set(slow + [fast[2]]))
        #expect(Set(try await store.audio(of: fastVoice).pieceIDs) == Set(slow + fast))

        let removed = try await store.removeVoice(fastVoice.ignoringRate, holds: [download])
        #expect(removed == preview)
        #expect(storedIDs == Set(fast[0..<2] + other))
    }

    @Test func storedPiecesAndFingerprintsOfADownload() async throws {
        let store = fixture.store()
        let slow = try await storePieces(store, 0..<2, voice: voice)
        let fast = try await storePieces(store, 2..<4, voice: fastVoice)
        _ = try await storePieces(store, 0..<1, book: bookB)
        let arriving = try await store.openSink(for: plannedPiece(sentences, 5..<6, voice: fastVoice))
        try await arriving.append(audio(500))

        #expect(try await store.storedPieces(bookID: bookA, fingerprints: [fastVoice]).map(\.id) == fast)
        #expect(Set(try await store.storedPieces(bookID: bookA, fingerprints: [voice, fastVoice]).map(\.id)) == Set(slow + fast))
        #expect(try await store.storedPieces(bookID: bookA, fingerprints: []).isEmpty)
        #expect(try await store.storedFingerprints(bookID: bookA, chapterIndex: 0) == [voice, fastVoice])
        #expect(try await store.storedFingerprints(bookID: bookA, chapterIndex: 3).isEmpty)
        #expect(Set(try await store.retentionPieces(bookID: bookA).map(\.id)) == Set(slow + fast))
        #expect(try await store.retentionPieces().count == 5)
    }

    @Test func totalsByKind() async throws {
        let store = fixture.store()
        _ = try await storePieces(store, 0..<2)
        _ = try await storePieces(store, 2..<5, isPinned: true)
        _ = try await storePieces(store, 5..<6)
        // Neither audio still arriving nor audio the voice could not make counts.
        let arriving = try await store.openSink(for: plannedPiece(sentences, 6..<7))
        try await arriving.append(audio(500))
        try await store.recordUnusable(plannedPiece(sentences, 7..<8))
        // One download holds 0...2 (the pinned piece 2 counts as the download's), shared by a second.
        let totals = try await store.storedAudioTotals(holds: [hold(0..<3), hold(1..<3)])
        #expect(totals[.downloads] == StoredAudioTotal(pieceCount: 3, byteCount: 3_000, seconds: 900))
        #expect(totals[.kept] == StoredAudioTotal(pieceCount: 2, byteCount: 2_000, seconds: 600))
        #expect(totals[.other] == StoredAudioTotal(pieceCount: 1, byteCount: 1_000, seconds: 300))
    }

    /// design-3 §7.6: the audio root is kept out of backups again at every launch, because
    /// some file operations reset the flag.
    @Test func theBackupExclusionIsReappliedAtLaunch() async throws {
        _ = try await fixture.store().reconcile()
        // A new URL each time: a URL caches the resource values it has read or set.
        func isExcluded() throws -> Bool {
            try URL(fileURLWithPath: fixture.root.path, isDirectory: true)
                .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
        }
        #expect(try isExcluded())
        var url = URL(fileURLWithPath: fixture.root.path, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try url.setResourceValues(values)
        #expect(try !isExcluded())
        // The next launch.
        _ = try await fixture.store().reconcile()
        #expect(try isExcluded())
    }
}
