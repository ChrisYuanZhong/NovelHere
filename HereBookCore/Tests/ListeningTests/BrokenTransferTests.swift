import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Playback
import Storage
import Testing
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// A transfer that breaks while its audio plays, through the real modules (decision 81, PLAN
/// 6.7 rule 5): the listener hears every sample that arrived, the sentence the audio ran out
/// in is read again from its start (from one unit before, where the alignment of audio still
/// arriving is not sure), the rest of the piece is bought again, and nothing of the broken
/// transfer is stored.
@MainActor @Suite(.serialized) struct BrokenTransferTests {
    /// One chapter of the story twice over, so that pieces of 600 characters fit.
    static let book = (Array(TestContent.paragraphs[1...14]) + Array(TestContent.paragraphs[1...14])).joined(separator: "\n")

    /// A rig with the test config and the book, every answer held, playing from the start.
    private func playing(requestSize: Int? = nil, firstRequestSize: Int? = nil) async throws -> (ServicesRig, BookRecord) {
        let rig = ServicesRig()
        try await rig.launch()
        let configs = try await rig.importConfig()
        for id in configs {
            if let requestSize { try await rig.services.setConfigRequestSize(requestSize, id: id) }
            if let firstRequestSize { try await rig.services.setConfigFirstRequestSize(firstRequestSize, id: id) }
        }
        let book = try await rig.importBook(Self.book)
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2)
        return (rig, book)
    }

    /// Delivers request `index`'s answer up to `share` of it as a stream does, `seconds` of
    /// audio (6,000 bytes each) every half second, while playback goes on.
    private func stream(_ rig: ServicesRig, request index: Int, upTo share: Double, seconds: Double) async {
        let bytes = AzureAudio.answer(forCharacters: rig.cloud.requests[index].request.text.count).count
        var delivered = 0.0
        while delivered < share {
            delivered = min(share, delivered + seconds * 6_000 / Double(bytes))
            rig.cloud.deliverPart(of: index, share: delivered)
            await rig.step(0.5)
        }
    }

    /// The arriving item of the queue.
    private func arrivingItem(_ rig: ServicesRig) throws -> QueuedItem {
        try #require(rig.services.coordinator.queue.first { $0.cloudRun?.layout.isArriving == true })
    }

    /// Steps until `item` has left the queue. Returns the highlight of the last step in
    /// which it played and the first one after it.
    private func runUntilItEnds(_ rig: ServicesRig, _ item: QueuedItem, limit: TimeInterval) async throws
        -> (last: SentencePosition, resumed: SentencePosition) {
        var last = try #require(rig.highlights.last)
        var elapsed: TimeInterval = 0
        while rig.services.coordinator.queue.contains(where: { $0.id == item.id }) {
            try #require(elapsed < limit, "the item did not end")
            last = try #require(rig.highlights.last)
            await rig.step(0.5)
            elapsed += 0.5
        }
        return (last, try #require(rig.highlights.last))
    }

    /// Where playback goes on after `item`'s audio ran out in `last`: the start of the unit
    /// before the one `last` is in, units bounded by the ends `entries` (the alignment's at
    /// the break) confirm.
    private func expectedResume(of item: QueuedItem, last: SentencePosition, entries: [Bool]) throws -> SentencePosition {
        let reached = try #require(item.sentences.firstIndex(of: last))
        let starts = (0...reached).filter { $0 == 0 || (entries.indices.contains($0) && entries[$0]) }
        return item.sentences[starts.dropLast().last ?? 0]
    }

    /// What the broken transfer of request `request` leaves: no row and no file of its
    /// piece, the store not held (the analysis that ended at the break is not a store
    /// failure), and the sentence playback went on at bought again.
    private func expectNothingKept(
        _ rig: ServicesRig, book: BookRecord, piece: UUID, request: Int, resumed: SentencePosition
    ) async throws {
        #expect(try rig.storeProblems() == [])
        #expect(rig.audioFiles().partial.isEmpty)
        #expect(try !rig.pieceRows(bookID: book.id).contains { $0.id == piece })
        #expect(await rig.services.scheduler.storeBlockedUntil == nil)
        let chapter = try await rig.chapter(0, of: book.id)
        let resumedText = chapter.sentences[resumed.sentenceIndex].ttsText
        #expect(rig.cloud.requests.dropFirst(request + 1).contains { $0.request.text.contains(resumedText) })
    }

    /// (a) The listener is at the arrival edge, waiting for more, when the connection is
    /// lost: playback goes on at once from the sentence the audio ran out in.
    @Test func aBreakAtTheArrivalEdgeGoesOnFromTheSentenceTheAudioRanOutIn() async throws {
        let (rig, book) = try await playing(firstRequestSize: 300)
        defer { rig.removeFiles() }
        // About ten seconds arrive. (While the renderer waits for bytes, every step of the
        // rig waits for its decoder: the edge is reached in steps of two seconds.)
        await stream(rig, request: 0, upTo: 0.15, seconds: 2)
        let item = try arrivingItem(rig)
        let piece = try #require(item.cloudRun?.pieceID)
        #expect(await rig.run(until: { rig.snapshot.state == .waitingForNetwork }, limit: 30, step: 2))
        let reached = try #require(rig.highlights.last)
        let entries = try arrivingItem(rig).cloudRun?.layout.entryPoints ?? []

        rig.cloud.breakTransfer(of: 0)
        rig.cloud.holdAnswers(false)
        let (last, resumed) = try await runUntilItEnds(rig, item, limit: 5)

        #expect(last == reached)
        #expect(resumed == (try expectedResume(of: item, last: last, entries: entries)))
        #expect(resumed.sentenceIndex <= last.sentenceIndex)
        // Playback goes on past where the audio ran out, with what is bought again.
        #expect(await rig.run(until: { (rig.highlights.last?.sentenceIndex ?? 0) > last.sentenceIndex }, limit: 60, step: 0.5))
        try await expectNothingKept(rig, book: book, piece: piece, request: 0, resumed: resumed)
    }

    /// (b) The listener is a minute behind the arrival edge, more than the renderer decodes
    /// ahead, when the connection is lost: everything that arrived is heard (the reader
    /// keeps the file after its name is gone), then playback goes on from the sentence the
    /// audio ran out in. The long answer is the second: a first one is never longer than
    /// `FirstRequestSize.range` allows.
    @Test func aBreakAMinuteAheadOfTheListenerIsHeardToItsEnd() async throws {
        let (rig, book) = try await playing(requestSize: 600)
        defer { rig.removeFiles() }
        rig.cloud.deliverWhole(of: 0)
        await rig.settle()
        #expect(await rig.run(until: { rig.cloud.requests.count > 1 }, limit: 30))
        await stream(rig, request: 1, upTo: 0.95, seconds: 4)
        // 48 kbit/s: 6,000 bytes a second.
        let arrived = Double(rig.cloud.requests[1].delivered) / 6_000
        try #require(arrived > 75, "\(arrived) s arrived")
        let item = try arrivingItem(rig)
        let piece = try #require(item.cloudRun?.pieceID)
        #expect(await rig.run(until: { rig.services.coordinator.queue.first?.id == item.id }, limit: 120))
        // Played to a minute before the end of what arrived (the item starts at sample 0).
        let played = await rig.renderer.position().map { CanonicalAudio.seconds(forSamples: $0.sample) } ?? 0
        try #require(played < arrived - 60, "\(played) s played")
        await rig.run(for: arrived - 60 - played, step: 0.5)
        #expect(rig.snapshot.state == .playing)
        let atBreak = try #require(rig.highlights.last)
        let breakAt = rig.clock.now()
        let entries = try arrivingItem(rig).cloudRun?.layout.entryPoints ?? []

        rig.cloud.breakTransfer(of: 1)
        rig.cloud.holdAnswers(false)
        let (last, resumed) = try await runUntilItEnds(rig, item, limit: 120)

        // A minute of audio was still to be heard, and it was.
        #expect(rig.clock.now() - breakAt > 59, "\(rig.clock.now() - breakAt) s after the break")
        #expect(last.sentenceIndex > atBreak.sentenceIndex)
        #expect(resumed == (try expectedResume(of: item, last: last, entries: entries)))
        #expect(resumed.sentenceIndex <= last.sentenceIndex)
        #expect(await rig.run(until: { (rig.highlights.last?.sentenceIndex ?? 0) > last.sentenceIndex }, limit: 90, step: 0.5))
        try await expectNothingKept(rig, book: book, piece: piece, request: 1, resumed: resumed)
    }
}
