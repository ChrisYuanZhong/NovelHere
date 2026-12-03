import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Testing
import TTSControl
import TTSPlanning
@testable import Listening
@testable import ListeningScheduler

/// The listening layer as the app gets it, from the import of a book to a relaunch, a
/// network cut, the on-device voice and back (PLAN 6.2-6.7, 6.11, 7, 11; M2 and M3 "done
/// when" at system level), with real Storage, AudioStore, AudioCodec, BookLibrary, scheduler,
/// coordinator and offline renderer. Only the network and the app's adapters are scripted.
@MainActor @Suite(.serialized) struct EndToEndTests {
    /// "向前缓冲" of 2 minutes, so the book (about nine minutes) has holes ahead to wait for.
    static let buffer = BufferSettings(aheadMinutes: 2)

    @Test func importPlayPauseRelaunchCutAndReturn() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(try await rig.importConfig() == [TestContent.configID])
        try await rig.services.update(ListeningSettings.buffer, to: Self.buffer)
        let book = try await rig.importBook()
        #expect(book.chapterCount == 6)
        let bookDirectory = rig.directory.appendingPathComponent("Books/\(book.id)")
        #expect(FileManager.default.fileExists(atPath: bookDirectory.appendingPathComponent("text.utf8").path))

        // Open: paused at the first sentence, nothing asked of the network yet.
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.settle()
        #expect(rig.snapshot.state == .paused)
        #expect(rig.snapshot.sentence?.sentenceIndex == 0)
        #expect(rig.cloud.requests.isEmpty)

        // Play from the start: a check, then one small first piece starting at the playhead.
        #expect(try await rig.services.coordinator.play() == .waitingForCloud)
        await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2)
        let chapter = try await rig.chapter(0, of: book.id)
        let first = try #require(rig.cloud.requests.first)
        #expect(first.request.text.hasPrefix(chapter.sentences[0].ttsText))
        #expect(first.request.text.count <= 2 * RequestSize.smallPieceCharacters)
        #expect(rig.cloud.checks.first.map { $0.passed && $0.at <= first.at } == true)

        // Each piece plays once it is stored: the highlight follows the pieces in order,
        // nothing runs out.
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 3))
        await rig.run(for: 40)
        #expect(rig.snapshot.state == .playing)
        #expect(Self.isInOrder(rig.highlights))
        let reached = try #require(rig.highlights.last)
        #expect(reached > SentencePosition(chapterIndex: 0, sentenceIndex: 4))
        #expect(!rig.states.drop { $0 != .playing }.contains(.waitingForNetwork))
        #expect(try rig.storeProblems() == [])
        #expect(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.count == rig.cloud.requests.count)

        // The position written is the sentence highlighted.
        let highlighted = try #require(rig.snapshot.sentence)
        let written = try #require(try await rig.storedPosition(bookID: book.id))
        #expect(written.position == TextPosition(
            chapterIndex: highlighted.chapterIndex, utf16Offset: highlighted.utf16Range.lowerBound))

        // Pause and resume: the same sentence, then on from it.
        await rig.services.coordinator.pause()
        await rig.settle()
        let paused = try #require(rig.snapshot.sentence)
        #expect(rig.snapshot.state == .paused)
        await rig.run(for: 2)
        #expect(rig.snapshot.sentence == paused)
        #expect(try await rig.services.coordinator.play() == .cloudAudio)
        await rig.run(for: 6)
        #expect(rig.snapshot.state == .playing)
        #expect(Self.isInOrder(rig.highlights))

        // Ledger: every request settled as received, nothing lost or pending.
        try await Self.expectLedger(of: rig, counted: rig.cloud.requests.map(\.counted).reduce(0, +))
        #expect(rig.mostStartsInAnyMinute <= 18)

        // Relaunch on the same directory: paused at the same sentence, and playing it again
        // buys nothing already stored.
        await rig.services.coordinator.pause()
        await rig.settle()
        let resumeAt = try #require(rig.snapshot.sentence)
        _ = try await rig.storedPosition(bookID: book.id)
        let countedBefore = rig.cloud.requests.map(\.counted).reduce(0, +)
        let storedBefore = try rig.pieceRows(bookID: book.id)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.snapshot.book?.bookID == book.id)
        #expect(next.snapshot.state == .paused)
        #expect(next.snapshot.sentence == resumeAt)
        #expect(try await next.services.coordinator.play() == .cloudAudio)
        await next.run(for: 4)
        #expect(next.snapshot.state == .playing)
        #expect(Self.isInOrder([SentencePosition(resumeAt)] + next.highlights))
        #expect(try next.storeProblems() == [])
        let storedAfter = try next.pieceRows(bookID: book.id)
        #expect(Set(storedBefore.map(\.id)).isSubset(of: Set(storedAfter.map(\.id))))

        // The network goes: nothing is sent, playback goes on from the buffer.
        await next.run(for: 10)
        let sentBeforeCut = next.cloud.requests.count
        let checksBeforeCut = next.cloud.checks.count
        await next.report(.noPath)
        await next.run(until: { next.snapshot.state != .playing }, limit: 150)
        #expect(next.cloud.requests.count - sentBeforeCut <= 1)
        #expect(next.cloud.checks.count == checksBeforeCut)
        #expect(next.sentWithoutPath == [])
        #expect(Self.isInOrder(next.highlights))

        // The buffer runs out: waiting for the network, then the on-device voice after the
        // grace (4 s), still sending nothing.
        #expect(next.snapshot.state == .waitingForNetwork)
        let waitingAt = next.clock.now()
        #expect(await next.run(until: { next.snapshot.state == .onDeviceVoice }, limit: 6))
        #expect(next.clock.now() - waitingAt >= LocalVoiceGrace.default.seconds! - 0.25)
        await next.run(for: 3)
        #expect(!next.voices.renders.isEmpty)
        #expect(next.sentWithoutPath == [])
        let localAt = try #require(next.snapshot.sentence)

        // The path comes back: a check, one small piece ahead of the on-device voice, and the
        // cloud voice again from its first sentence.
        let sentBeforeReturn = next.cloud.requests.count
        let checksBeforeReturn = next.cloud.checks.count
        await next.report(.wifi)
        #expect(await next.run(until: { next.snapshot.state == .playing }, limit: 30))
        let firstBack = try #require(next.cloud.requests.dropFirst(sentBeforeReturn).first)
        #expect(firstBack.request.text.count <= RequestSize.smallPieceCharacters)
        let checkBack = try #require(next.cloud.checks.dropFirst(checksBeforeReturn).first)
        #expect(checkBack.passed && checkBack.at <= firstBack.at)
        let cloudAgainAt = try #require(next.snapshot.sentence)
        #expect(cloudAgainAt.sentenceIndex > localAt.sentenceIndex || cloudAgainAt.chapterIndex > localAt.chapterIndex)
        #expect(Self.isInOrder(next.highlights))

        // Seek into a hole: a first piece at the target after the debounce.
        await next.run(for: 2)
        let sentBeforeSeek = next.cloud.requests.count
        try await next.services.coordinator.seek(to: TextPosition(chapterIndex: 5, utf16Offset: 0))
        await next.settle()
        #expect(await next.run(until: { next.cloud.requests.count > sentBeforeSeek }, limit: 3))
        let seekTarget = try await next.chapter(5, of: book.id)
        let afterSeek = try #require(next.cloud.requests.dropFirst(sentBeforeSeek).first)
        #expect(afterSeek.request.text.hasPrefix(seekTarget.sentences[0].ttsText))
        #expect(await next.run(until: { next.snapshot.state == .playing && next.snapshot.chapterIndex == 5 }, limit: 5))

        // Across both processes: the store is consistent, the limiter held, and the ledger
        // counted every request as received.
        await next.run(for: 2)
        #expect(try next.storeProblems() == [])
        #expect(next.mostStartsInAnyMinute <= 18)
        try await Self.expectLedger(of: next, counted: countedBefore + next.cloud.requests.map(\.counted).reduce(0, +))
    }

    // MARK: - Helpers

    /// The highlight never goes back.
    static func isInOrder(_ highlights: [SentencePosition]) -> Bool {
        zip(highlights, highlights.dropFirst()).allSatisfy { $0 <= $1 }
    }

    /// The key's ledger: `counted` received, nothing lost or pending (every response came
    /// whole).
    static func expectLedger(
        of rig: ServicesRig, counted: Int, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let secrets = rig.secrets.secrets(for: SecretReference(configID: TestContent.configID))
        let fingerprint = try #require(secrets?.keyFingerprint, sourceLocation: sourceLocation)
        let ledger = try #require(await rig.services.scheduler.ledger(forKey: fingerprint), sourceLocation: sourceLocation)
        let totals = await ledger.totals()
        #expect(totals == UsageTotals(committed: counted, lost: 0, pending: 0), sourceLocation: sourceLocation)
    }
}

extension SentencePosition {
    init(_ highlighted: HighlightedSentence) {
        self.init(chapterIndex: highlighted.chapterIndex, sentenceIndex: highlighted.sentenceIndex)
    }
}
