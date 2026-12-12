import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import AudioStore
@testable import ListeningScheduler

// design-3 §6.1, §6.2, §6.7 and §7.1-7.2 through the real scheduler: a download is planned
// after playback, at its config's request size and the `.download` class, with its frozen
// voice; it shares holes with playback of the same fingerprint, waits for storage, and its
// held audio is never evicted. Every scenario that stores audio checks that no sentence was
// bought twice for one fingerprint.

@Suite struct DownloadSchedulingTests {
    /// Every sentence of chapter 0 up to `last` stored for `fingerprint`.
    static func stored(
        _ harness: SchedulerHarness, through last: Int, fingerprint: VoiceFingerprint, chapter: Int = 0
    ) async throws -> Bool {
        let sentences = try await harness.sentences(chapter: chapter)
        guard let coverage = try await harness.store.storedAudio(
            bookID: TestBook.id, chapterIndex: chapter, fingerprints: [fingerprint], sentences: sentences
        )[fingerprint]?.coverage else { return false }
        return (0...last).allSatisfy { sentences[$0].isSkipped || coverage.isCovered($0) }
    }

    /// design-3 §12: with nothing playing it buys every hole of its range and stops. All its
    /// requests are buffering-purpose at the config's request size (no 100 or 20 first
    /// piece), at most 2 in flight, and `covered` comes once.
    @Test func aDownloadWithNothingPlayingBuysItsRangeAndStops() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        let end = try await harness.position(after: 40)
        let demand = harness.downloadDemand(end: end)
        await harness.setDownload(demand)
        var first = 0
        var mostInFlight = 0
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900) { index, request in
            mostInFlight = max(mostInFlight, harness.requests.count - index)
            return Responses.whole(SchedulerHarness.audio(for: request), chunks: 3)
        }
        await harness.settle()
        let sentences = try await harness.sentences()
        #expect(harness.requests.count >= 3)
        #expect(mostInFlight <= 2)
        #expect(harness.requestDiagnostics().allSatisfy { $0.purpose == .buffering })
        // At the config's size (300), never a 100 or a 20 first piece; a piece is whole
        // sentences, so it may end below the size or hold one long sentence.
        let firstPiece = try #require(harness.piecesByRequest[0])
        #expect(harness.requests[0].request.text.count > 150)
        for (index, piece) in harness.piecesByRequest {
            let characters = piece.range.reduce(0) { $0 + sentences[$1].characterCount }
            #expect(characters <= 300 || piece.range.count == 1, "request \(index): \(characters)")
        }
        #expect(firstPiece.range.lowerBound == 0)
        #expect(harness.noSentenceBoughtTwice())
        #expect(try await Self.stored(harness, through: 40, fingerprint: demand.voice.fingerprint))
        // Nothing beyond the range.
        #expect(harness.piecesByRequest.values.allSatisfy { $0.range.lowerBound <= 40 })
        #expect(recorder.coveredCount == 1)
        #expect(recorder.stored.count == harness.requests.count)
        #expect(recorder.stored.last?.cursor == end)
        #expect(recorder.stored.allSatisfy { $0.counted > 0 && $0.characters > 0 && $0.bytes > 0 })
    }

    /// design-3 §6.2: same book, same fingerprint: playback and the download count each
    /// other's requests in flight as covered, so the text is bought once.
    @Test func playbackAndTheDownloadOfOneFingerprintBuyEachSentenceOnce() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 1)
        let demand = harness.downloadDemand(end: try await harness.position(after: 40))
        await harness.setDownload(demand)
        var first = 0
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        let purposes = Set(harness.requestDiagnostics().map(\.purpose))
        #expect(purposes.contains(.buffering))
        #expect(purposes.contains(.interactive) || purposes.contains(.playback))
        #expect(harness.noSentenceBoughtTwice())
        #expect(try await Self.stored(harness, through: 40, fingerprint: demand.voice.fingerprint))
    }

    /// design-3 §6.1: neither the on-device voice chosen for playback nor playback's seek
    /// debounce holds a download.
    @Test func theOnDeviceVoiceAndTheSeekDebounceDoNotHoldIt() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.playing, at: 0, voice: .onDevice)
        let start = TextPosition(chapterIndex: 1, utf16Offset: 0)
        await harness.setDownload(harness.downloadDemand(start: start, end: try await harness.endOfChapter(1)))
        #expect(harness.requests.count >= 1)
        #expect(harness.piecesByRequest.isEmpty)
        await harness.notePieces()
        #expect(harness.piecesByRequest[0]?.chapter == 1)

        // A seek while listening is debounced for playback; the download goes at once.
        let other = try SchedulerHarness()
        defer { other.removeFiles() }
        await other.start()
        let now = other.clock.now()
        await other.listen(.waitingForNetwork(since: now), at: 30, generation: 2)
        await other.setDownload(other.downloadDemand(start: start, end: try await other.endOfChapter(1)))
        await other.notePieces()
        let downloadRequests = other.piecesByRequest.filter { $0.value.chapter == 1 }
        #expect(!downloadRequests.isEmpty)
        #expect(other.requests.first.map { $0.at == now } == true)
    }

    /// design-3 §6.1: a deleted book stops the download; responses on their way settle.
    @Test func aDeletedBookStopsIt() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        let sent = harness.requests.count
        #expect(sent >= 1)
        try await harness.deleteBook(TestBook.id)
        for index in 0..<sent {
            harness.provider.deliver(Responses.whole(SchedulerHarness.audio(for: harness.requests[index].request)), to: index)
        }
        await harness.settle()
        await harness.advance(by: 300)
        #expect(harness.requests.count == sent)
        #expect(await harness.scheduler.flights.isEmpty)
    }

    /// A deletion that failed after `forgetBook` keeps the book: its download goes on.
    @Test func aBookWhoseDeletionFailedIsDownloadedAgain() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.scheduler.forgetBook(TestBook.id)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        #expect(harness.requests.isEmpty)
        await harness.scheduler.bookDeletionFailed(TestBook.id)
        await harness.settle()
        #expect(!harness.requests.isEmpty)
    }

    /// design-3 §6.7: under 200 MB free the download waits with "Not enough storage" and
    /// sends nothing, not even a check; free space is read again after a minute.
    @Test func underTwoHundredMegabytesFreeItWaitsForStorage() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        harness.freeSpace.bytes = 150_000_000
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        await harness.advance(by: 30)
        #expect(harness.requests.isEmpty)
        #expect(harness.checks.isEmpty)
        #expect(recorder.lastWait == .storage)
        harness.freeSpace.bytes = 5_000_000_000
        await harness.advance(by: 31)
        #expect(!harness.requests.isEmpty)
        #expect(recorder.events.contains { if case .running = $0 { true } else { false } })
    }

    /// design-3 §6.7: a sink that fails for space holds the download (the download-aware
    /// store hold), and the next recheck with room continues from the hole.
    @Test func aSinkThatFailsForSpaceHoldsTheDownloadUntilARecheckFindsRoom() async throws {
        let full = Mutex(false)
        var files = PosixFiles()
        files.fault = { step in step == .write && full.withLock { $0 } ? ENOSPC : nil }
        let harness = try SchedulerHarness(files: files)
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        await harness.notePieces()
        let sent = harness.requests.count
        try #require(sent >= 1)
        full.withLock { $0 = true }
        for index in 0..<sent {
            harness.provider.deliver(Responses.whole(SchedulerHarness.audio(for: harness.requests[index].request)), to: index)
        }
        await harness.settle()
        #expect(await harness.scheduler.storeBlockedUntil != nil)
        #expect(recorder.lastWait == .storage)
        await harness.advance(by: 30)
        #expect(harness.requests.count == sent)

        full.withLock { $0 = false }
        await harness.advance(by: 31)
        try #require(harness.requests.count > sent)
        await harness.notePieces()
        // The first hole again: the piece the full disk did not keep.
        #expect(harness.piecesByRequest[sent]?.range.lowerBound == harness.piecesByRequest[0]?.range.lowerBound)
    }

    /// design-3 §6.1, §6.2: a speed change for playback mid-download. The download keeps its
    /// frozen speed; its flights count as covered for its own fingerprint only, so playback at
    /// the new speed is not blocked; nothing of the range is bought twice by the download.
    @Test func playbackAtAnotherSpeedIsNotBlockedAndTheDownloadKeepsItsSpeed() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let demand = harness.downloadDemand(end: try await harness.position(after: 40))
        await harness.setDownload(demand)
        await harness.notePieces()
        try #require(harness.piecesByRequest[0]?.range.lowerBound == 0)
        let before = harness.requests.count
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 1)
        await harness.notePieces()
        // Playback's first piece at 1.5x starts at the playhead, inside the download's flight.
        let playback = harness.requests.indices.filter { harness.requests[$0].request.config.serverRate == "1.50" }
        #expect(playback.first.map { $0 >= before } == true)
        #expect(playback.first.flatMap { harness.piecesByRequest[$0]?.range.lowerBound } == 0)
        var first = 0
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        let downloads = harness.requests.filter { $0.request.config.fingerprint == demand.voice.fingerprint }
        #expect(downloads.allSatisfy { $0.request.config.serverRate == nil })
        #expect(harness.noSentenceBoughtTwice())
        #expect(try await Self.stored(harness, through: 40, fingerprint: demand.voice.fingerprint))
    }

    /// design-3 §6.1, §7.1-7.2: the config is edited mid-download (pitch, then the output
    /// format). The next requests use the frozen settings, their fingerprint is the
    /// download's, and a 1 MB size cap with nothing kept behind evicts none of them.
    @Test func aConfigEditedMidDownloadKeepsTheFrozenVoiceAndHoldsEverything() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let demand = harness.downloadDemand(end: try await harness.position(after: 40))
        await harness.scheduler.setDownloadHolds([demand.hold])
        await harness.setDownload(demand)
        var first = 0
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 5, quiet: 2)
        var edited = Configs.a
        edited.azure?.pitch = "+10%"
        await harness.scheduler.setConfigs([edited])
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 5, quiet: 2)
        edited.azure?.outputFormat = "audio-24khz-96kbitrate-mono-mp3"
        await harness.scheduler.setConfigs([edited])
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        #expect(harness.requests.allSatisfy { $0.request.config.fingerprint == demand.voice.fingerprint })
        #expect(harness.requests.allSatisfy { $0.request.config.azure?.pitch == nil })
        #expect(try await Self.stored(harness, through: 40, fingerprint: demand.voice.fingerprint))
        let pieces = try harness.database.audioPieces.summaries(bookID: TestBook.id).filter { $0.state == .complete }
        #expect(pieces.allSatisfy { $0.fingerprint == demand.voice.fingerprint })

        // Retention with a 1 MB cap and nothing kept behind the playhead (sentence 45).
        await harness.scheduler.setSettings(SchedulerSettings(buffer: BufferSettings(
            behind: .audioMinutes(0), sizeCapBytes: 1_000_000, resumeReserveSeconds: 0)))
        await harness.listen(.paused, at: 45)
        await harness.setDownload(nil)
        await harness.advance(by: 61)
        await harness.scheduler.applyRetentionIfDue()
        let kept = try harness.database.audioPieces.summaries(bookID: TestBook.id).filter { $0.state == .complete }
        #expect(kept.count == pieces.count)
        #expect(pieces.reduce(0) { $0 + $1.byteCount } > 1_000_000)

        // Without the hold the same retention evicts.
        await harness.scheduler.setDownloadHolds([])
        await harness.advance(by: 61)
        await harness.scheduler.applyRetentionIfDue()
        let left = try harness.database.audioPieces.summaries(bookID: TestBook.id).filter { $0.state == .complete }
        #expect(left.count < pieces.count)
    }

    /// design-3 §6.1, §6.6: its config deleted mid-download, it waits ("was removed or
    /// turned off") and sends nothing; "Continue with B" (a `manual` voice) buys from the
    /// hole, never what A stored.
    @Test func aDeletedConfigWaitsAndContinueWithAnotherVoiceBuysTheRest() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start([Configs.a, Configs.b])
        await recorder.start(harness.scheduler)
        let end = try await harness.position(after: 40)
        let demand = harness.downloadDemand(end: end)
        await harness.setDownload(demand)
        await harness.notePieces()
        let sentByA = harness.requests.count
        try #require(sentByA >= 1)
        await harness.scheduler.setConfigs([Configs.b])
        for index in 0..<sentByA {
            harness.provider.deliver(Responses.whole(SchedulerHarness.audio(for: harness.requests[index].request)), to: index)
        }
        await harness.settle()
        await harness.advance(by: 120)
        #expect(harness.requests.count == sentByA)
        #expect(recorder.lastWait == .voiceRemoved)

        // Settled after its voice went: no cursor was found for them, the old one stays.
        #expect(recorder.stored.suffix(sentByA).allSatisfy { $0.cursor == nil })
        let cursor = demand.cursor
        let manual = Configs.downloadVoice(Configs.b, from: cursor, reason: .manual)
        await harness.setDownload(harness.downloadDemand(
            voice: manual, end: end, cursor: cursor, fingerprints: [demand.voice.fingerprint]))
        var first = sentByA
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        #expect(harness.requests.count > sentByA)
        #expect(harness.requests.dropFirst(sentByA).allSatisfy { $0.request.config.fingerprint == manual.fingerprint })
        let byA = Set(harness.piecesByRequest.filter { $0.key < sentByA }.flatMap { Array($0.value.range) })
        let byB = Set(harness.piecesByRequest.filter { $0.key >= sentByA }.flatMap { Array($0.value.range) })
        #expect(byA.isDisjoint(with: byB))
        #expect(recorder.coveredCount == 1)
        // Sending with the new voice ends the old voice's wait on the runner's side.
        #expect(recorder.lastWait == nil)
    }

    /// design-3 §7.5: a download deleted while a response is in flight: the response is
    /// stored as ordinary audio, outside any hold, and a later retention pass may evict it.
    @Test func aResponseOfADeletedDownloadIsOrdinaryAudio() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        let demand = harness.downloadDemand(end: try await harness.position(after: 40))
        await harness.scheduler.setDownloadHolds([demand.hold])
        await harness.setDownload(demand)
        let sent = harness.requests.count
        try #require(sent >= 1)
        await harness.setDownload(nil)
        await harness.scheduler.setDownloadHolds([])
        for index in 0..<sent {
            harness.provider.deliver(Responses.whole(SchedulerHarness.audio(for: harness.requests[index].request)), to: index)
        }
        await harness.settle()
        #expect(harness.requests.count == sent)
        let stored = try harness.database.audioPieces.summaries(bookID: TestBook.id).filter { $0.state == .complete }
        #expect(stored.count == sent)
        // A download that no longer runs keeps its cursor: an earlier request may have failed.
        #expect(recorder.stored.count == sent)
        #expect(recorder.stored.allSatisfy { $0.cursor == nil })
        await harness.scheduler.setSettings(SchedulerSettings(buffer: BufferSettings(
            behind: .audioMinutes(0), sizeCapBytes: 1, resumeReserveSeconds: 0)))
        await harness.listen(.paused, at: 60)
        await harness.advance(by: 61)
        await harness.scheduler.applyRetentionIfDue()
        let left = try harness.database.audioPieces.summaries(bookID: TestBook.id).filter { $0.state == .complete }
        #expect(left.count < stored.count)
    }
}

/// design-3 §6.2, §5.4: while a background task is attached, the download and the playing
/// book's far-ahead buffer take turns for the `.download` class; without one the far-ahead
/// buffer goes first.
@Suite struct DownloadTurnTakingTests {
    /// The buffering requests (far-ahead at 1x, the download at 1.25x) in the order sent.
    static func bufferingOrder(taskAttached: Bool) async throws -> [String] {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.playing, at: 0, stayed: 600)
        let start = TextPosition(chapterIndex: 2, utf16Offset: 0)
        let demand = harness.downloadDemand(
            voice: Configs.downloadVoice(Configs.a, speed: 1.25), start: start, end: try await harness.endOfChapter(2),
            speed: 1.25, taskAttached: taskAttached)
        await harness.setDownload(demand)
        var first = 0
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 240, quiet: 30)
        let purposes = harness.requestDiagnostics()
        return harness.requests.indices.compactMap { index -> String? in
            let config = harness.requests[index].request.config
            if config.serverRate == "1.25" { return "download" }
            return purposes.indices.contains(index) && purposes[index].purpose == .buffering ? "far" : nil
        }
    }

    /// While both want a slot, the far-ahead buffer and the download alternate: no two
    /// far-ahead starts in a row, and downloads between the first and the last of them.
    @Test func withATaskAttachedTheyTakeTurns() async throws {
        let order = try await Self.bufferingOrder(taskAttached: true)
        let firstFar = try #require(order.firstIndex(of: "far"), "\(order)")
        let lastFar = try #require(order.lastIndex(of: "far"), "\(order)")
        try #require(lastFar > firstFar, "\(order)")
        let overlap = order[firstFar...lastFar]
        #expect(!zip(overlap, overlap.dropFirst()).contains { $0 == "far" && $1 == "far" }, "\(order)")
        #expect(overlap.contains("download"), "\(order)")
    }

    /// The strict order: the download gets the slot only while the far-ahead buffer wants
    /// none, so once the far-ahead buffer starts it keeps the slot until it is at its target.
    @Test func withoutATaskTheFarAheadBufferGoesFirst() async throws {
        let order = try await Self.bufferingOrder(taskAttached: false)
        let firstFar = try #require(order.firstIndex(of: "far"), "\(order)")
        let lastFar = try #require(order.lastIndex(of: "far"), "\(order)")
        try #require(lastFar > firstFar, "\(order)")
        #expect(!order[firstFar...lastFar].contains("download"), "\(order)")
        #expect(order.contains("download"), "\(order)")
    }
}
