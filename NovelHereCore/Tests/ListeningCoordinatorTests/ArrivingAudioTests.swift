import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Responses still arriving (PLAN 6.7 rule 5, restored by decision 85): played from their
/// start while they arrive, highlighted with provisional offsets, entered in the middle only
/// at an entry point the arrived audio confirms, and, when the transfer broke (decision 81),
/// played to the end of what arrived and gone on from the sentence the audio ran out in; a
/// broken piece whose item has not started is not heard at all.
@MainActor @Suite struct ArrivingAudioTests {
    @Test func anArrivingResponseIsPlayedThroughAndHighlightedWithItsEstimates() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let arriving = Fixture.arriving(chapter, sentences: 0..<3)
        harness.setAudio(Fixture.audio(chapter, arriving: [arriving]))
        await harness.start()
        #expect(try await harness.openAndPlay() == .cloudAudio)
        let run = try #require(harness.queue.first?.cloudRun)
        #expect(run.pieceID == arriving.pieceID)
        #expect(run.layout.isArriving)
        #expect(run.plan.sentences == [0, 1, 2])
        await harness.play(item: 0)

        // The first estimates come in: highlight may use them, confidence or not.
        let offsets = [0.13, 1.9, 3.7].map { StoredPiece.SentenceOffset(time: $0, confidence: 0) }
        await harness.publish(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3, offsets: offsets, id: arriving.pieceID)], revision: 2))
        #expect(harness.queue.first?.cloudRun?.layout.entryStarts == [0.13, 1.9, 3.7])
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 2)))
        // The boundary timer the estimates set reads the position (a speed change used to,
        // but the speed is synthesized now and leaves the renderer at 1x).
        let boundary = try #require(harness.coordinator.boundaryDeadline)
        await harness.advance(to: boundary)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.coordinator.boundaryDeadline.map { abs($0 - (boundary + 1.7)) < 1e-9 } == true)
    }

    /// A start inside a response still arriving, at a sentence its audio has not reached
    /// (decision 85, the owner: "do not stop the download and just let user wait"): nothing
    /// earlier is played from the arrival edge, the listener waits, and playback starts
    /// there once the stream's audio confirms it.
    @Test func anArrivingResponseIsEnteredInTheMiddleOnceTheStreamReachesIt() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let estimates = [0.13, 1.9, 3.7].map { StoredPiece.SentenceOffset(time: $0, confidence: 0) }
        let id = UUID()
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3, offsets: estimates, id: id)]))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[2].sentence.range.lowerBound)))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.isEmpty)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.highlighted == harness.sentence(0, 2))

        // The stream confirms the end after sentence 0 only: still before the target.
        let partly = zip([0.13, 1.9, 3.7], [0.0, 0.9, 0]).map { StoredPiece.SentenceOffset(time: $0, confidence: $1) }
        await harness.publish(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3, offsets: partly, id: id)], revision: 2))
        #expect(harness.queue.isEmpty)

        // Confirmed by the audio: entered there, with no seek.
        let confirmed = [0.13, 1.9, 3.7].map { StoredPiece.SentenceOffset(time: $0, confidence: 0.9) }
        await harness.publish(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3, offsets: confirmed, id: id)], revision: 3))
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 2)
        #expect(harness.queue.first?.cloudRun?.plan.startSample == CanonicalAudio.sampleCount(forSeconds: 3.7))
    }

    /// Past the arrival edge the target is entered as in stored audio: at the start of its
    /// unit when its own start is not confirmed but a later end is.
    @Test func anArrivingResponseThatPassedTheTargetIsEnteredAtItsUnitStart() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let offsets = zip([0.13, 1.9, 3.7, 5.5], [0.0, 0.9, 0, 0.9]).map { StoredPiece.SentenceOffset(time: $0, confidence: $1) }
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<4, offsets: offsets)]))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[2].sentence.range.lowerBound)))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
        #expect(harness.queue.first?.cloudRun?.plan.startSample == CanonicalAudio.sampleCount(forSeconds: 1.9))
    }

    /// An arriving piece of four sentences whose ends after sentences 0 and 1 the audio
    /// confirms; sentence 3's start is an estimate. A stored piece follows it. Played, with
    /// the highlight at 6 s: in sentence 3 by the estimates.
    private func playIntoTheEstimates(_ harness: Harness) async throws -> (later: PieceRecord, following: RenderItemID) {
        let chapter = await harness.chapter(0)
        let id = UUID()
        let later = Fixture.piece(chapter, sentences: 4..<6)
        harness.pieces.add(later)
        let offsets = zip([0.13, 1.9, 3.7, 5.5], [1.0, 0.9, 0.9, 0]).map { StoredPiece.SentenceOffset(time: $0, confidence: $1) }
        harness.setAudio(Fixture.audio(chapter, stored: [later], arriving: [Fixture.arriving(chapter, sentences: 0..<4, offsets: offsets, id: id)]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.queue.compactMap(\.cloudRun?.pieceID) == [id, later.id])
        await harness.play(item: 0)
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 6)))
        while let boundary = harness.coordinator.boundaryDeadline, harness.highlighted != harness.sentence(0, 3) {
            await harness.advance(to: boundary)
        }
        #expect(harness.highlighted == harness.sentence(0, 3))
        #expect(harness.queue[0].reached == 3)
        return (later, harness.queue[1].id)
    }

    /// Decision 81: nothing of a broken transfer is kept, and the piece leaves the
    /// chapter's audio while its item still plays what arrived. Nothing is queued behind
    /// it; when it ends, however the renderer says so, playback goes on a unit before the
    /// one the highlight reached (sentence 3 is in the unit that starts at the confirmed
    /// end before sentence 2; the unit before that starts at sentence 1), so that an
    /// estimate that ran ahead of the audio, or one wrong confirmed end, costs a sentence
    /// said again and never one passed over.
    @Test func aPieceNotKeptEndsItsItemWhereItsAudioRanOutAndNothingIsQueuedBehindIt() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let (later, following) = try await playIntoTheEstimates(harness)
        harness.renderer.clearCalls()

        await harness.publish(Fixture.audio(chapter, stored: [later], revision: 2))

        #expect(harness.renderer.calls.contains(.truncate(following, 0)))
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.queue.count == 1)
        #expect(harness.queue[0].lostItsPiece)
        await harness.advance(by: 5)
        #expect(harness.queue.count == 1)

        // The renderer played every sample that arrived and ends the item.
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
    }

    /// The renderer may report first: the item failed at the end of what arrived (the
    /// transfer broke) before the scheduler published the chapter without it. Playback
    /// goes on from the same place, from what is there now.
    @Test func anArrivingItemThatFailsGoesOnAUnitBeforeTheSentenceItReached() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let (later, _) = try await playIntoTheEstimates(harness)
        harness.setAudio(Fixture.audio(chapter, stored: [later], revision: 2))
        harness.renderer.clearCalls()

        await harness.deliver(.failed(harness.queue[0].id))

        #expect(harness.renderer.calls.first == .stop)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.queue.allSatisfy { !$0.lostItsPiece })
    }

    /// In the first unit there is no unit before it: playback goes on at the piece's start.
    @Test func anArrivingItemThatFailsInItsFirstUnitGoesOnAtItsStart() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let estimates = [0.13, 1.9, 3.7].map { StoredPiece.SentenceOffset(time: $0, confidence: 0) }
        let id = UUID()
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3, offsets: estimates, id: id)]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 3)))
        await harness.advance(to: try #require(harness.coordinator.boundaryDeadline))
        #expect(harness.highlighted == harness.sentence(0, 1))
        harness.setAudio(Fixture.audio(chapter, revision: 2))

        await harness.deliver(.failed(harness.queue[0].id))

        #expect(harness.highlighted == harness.sentence(0, 0))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
    }

    // MARK: - Cut off while it arrives (rule 1: never past audio not heard)

    // In `playIntoTheEstimates` the highlight reached sentence 3 by the estimates, while
    // the audio may still be in sentence 2, or, when the end the aligner confirmed before
    // sentence 2 is a pause inside sentence 1, still in sentence 1. Starting again at the
    // highlight would pass over the rest of the sentence really playing, or a whole one.
    // Every cut goes on where a break would: the start of the unit before (sentence 1).

    /// A speed change while the piece arrives starts again at sentence 1, with the retune
    /// ramp anchored there.
    @Test func aSpeedChangeWhileThePieceArrivesStartsAgainAUnitBeforeTheHighlight() async throws {
        let harness = Harness()
        _ = try await playIntoTheEstimates(harness)

        await harness.coordinator.setRate(1.5)
        await harness.settle()

        #expect(harness.restarts == 1)
        #expect(harness.coordinator.playhead == harness.sentence(0, 1))
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1)))
    }

    /// An engine reset while the piece arrives queues it again from sentence 1.
    @Test func anEngineResetWhileThePieceArrivesQueuesAgainAUnitBeforeTheHighlight() async throws {
        let harness = Harness()
        _ = try await playIntoTheEstimates(harness)
        let last = RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 6))

        await harness.deliver(.engineReset(lastPosition: last))

        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
    }

    /// The listening position stored while the piece arrives is sentence 1's, so a
    /// relaunch resumes there; paused until the decoded audio is let go, the next play
    /// starts there too.
    @Test func whileThePieceArrivesThePositionStoredAndAColdResumeAreAUnitBeforeTheHighlight() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        _ = try await playIntoTheEstimates(harness)

        await harness.coordinator.pause()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position.utf16Offset == chapter.sentences[1].sentence.range.lowerBound)

        let window = try #require(harness.coordinator.keepReadyDeadline)
        await harness.advance(to: window)
        #expect(harness.coordinator.lifecycle.phase == .pausedCold)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
    }

    /// Once the piece is whole, its own offsets place the position (sentence 3 starts at
    /// 6.13 s, after the 6 s played): the highlight goes back to sentence 2, where a speed
    /// change then starts again, instead of keeping the estimate that ran ahead.
    @Test func onceThePieceIsWholeItsOwnOffsetsReplaceTheEstimatesItReached() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let (later, _) = try await playIntoTheEstimates(harness)
        var whole = Fixture.piece(chapter, sentences: 0..<4)
        whole.piece.id = try #require(harness.queue.first?.cloudRun?.pieceID)
        harness.pieces.add(whole)

        await harness.publish(Fixture.audio(chapter, stored: [whole, later], revision: 2))
        #expect(harness.queue.first?.cloudRun?.layout.isArriving == false)
        #expect(harness.highlighted == harness.sentence(0, 2))

        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.coordinator.playhead == harness.sentence(0, 2))
    }

    /// Decision 85: a broken answer whose item has not started is discarded whole. Nothing
    /// of it is heard (its item leaves the renderer before it plays), and once the item
    /// before it ends, playback goes on at its first sentence: no sentence is said twice.
    @Test func aBrokenPieceWhoseItemHasNotStartedIsDiscardedWhole() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let first = Fixture.piece(chapter, sentences: 0..<2)
        harness.pieces.add(first)
        let arriving = Fixture.arriving(chapter, sentences: 2..<6)
        harness.setAudio(Fixture.audio(chapter, stored: [first], arriving: [arriving]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.queue.compactMap(\.cloudRun?.pieceID) == [first.id, arriving.pieceID])
        await harness.play(item: 0)
        let queued = harness.queue[1].id
        harness.renderer.clearCalls()

        // The transfer breaks: the chapter's audio no longer has the piece.
        await harness.publish(Fixture.audio(chapter, stored: [first], revision: 2))

        #expect(harness.renderer.calls.contains(.truncate(queued, 0)))
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.queue.count == 1)
        #expect(!harness.queue[0].lostItsPiece)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.queue.isEmpty)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)

        // The piece bought again begins at sentence 2, at its start.
        let retry = Fixture.arriving(chapter, sentences: 2..<6)
        await harness.publish(Fixture.audio(chapter, stored: [first], arriving: [retry], revision: 3))
        let run = try #require(harness.queue.first?.cloudRun)
        #expect(run.pieceID == retry.pieceID)
        #expect(run.plan.sentences == [2, 3, 4, 5])
        #expect(run.plan.startSample == 0)
    }

    /// A stored item whose source throws (a read or a decode that failed, the piece
    /// removed) goes on from the start of the sentence it was in: what was cut off is heard
    /// again from its start, nothing is passed over (decision 83, kept).
    @Test func aStoredItemThatFailsGoesOnAtTheSentenceItReached() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 3)))
        await harness.advance(to: try #require(harness.coordinator.boundaryDeadline))
        #expect(harness.highlighted == harness.sentence(0, 1))
        harness.renderer.clearCalls()

        await harness.deliver(.failed(harness.queue[0].id))

        #expect(harness.renderer.calls.first == .stop)
        #expect(harness.highlighted == harness.sentence(0, 1))
        let plan = try #require(harness.queue.first?.cloudRun?.plan)
        #expect(plan.firstEntry == 1)
        #expect(plan.sentences == [1, 2])
        #expect(plan.startSample == CanonicalAudio.sampleCount(forSeconds: 2.13))
    }

    @Test func eventsComeInThroughTheStreams() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        let item = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: item, sample: 0))
        harness.renderer.emit(.started(item))
        await harness.waitUntil { harness.coordinator.snapshot.state == .playing }
        #expect(harness.coordinator.snapshot.state == .playing)

        let level = BufferLevel(storedAheadSeconds: 42, plannedAheadSeconds: 50, targetAheadSeconds: 300, settingAheadSeconds: 600)
        harness.scheduler.emit(.buffer(level))
        await harness.waitUntil { harness.coordinator.snapshot.buffer == level }
        #expect(harness.coordinator.snapshot.buffer == level)
    }

    @Test func aStoredPieceIsDecodedFromTheEntryItIsEnteredAt() async throws {
        // Real Azure audio (Lu Xun, public domain), two sentences; the second is entered at
        // a detected silence 1.5 s in.
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let mp3 = try Data(contentsOf: fixtures.appending(path: "A_80_run1.mp3"))
        let text = try String(contentsOf: fixtures.appending(path: "A_80_run1.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let harness = Harness(chapters: [ChapterContent(title: "故乡", text: text)])
        let chapter = await harness.chapter(0)
        #expect(chapter.sentences.count == 2)
        var record = Fixture.piece(chapter, sentences: 0..<2, seconds: 1.37, confidences: [1, 1])
        record.piece.byteCount = mp3.count
        harness.pieces.add(record, bytes: mp3)
        harness.setAudio(Fixture.audio(chapter, stored: [record]))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[1].sentence.range.lowerBound)))
        _ = try await harness.coordinator.play()
        await harness.settle()

        let plan = try #require(harness.queue.first?.cloudRun?.plan)
        #expect(plan.startSample == CanonicalAudio.sampleCount(forSeconds: 1.5))
        let item = try #require(harness.renderer.items.first)
        let first = try #require(try await item.source.next(maxSamples: 4_800))
        #expect(first.startSample == plan.startSample)
        #expect(first.samples.count == 4_800)
        var total = first.samples.count
        while let chunk = try await item.source.next(maxSamples: 24_000) { total += chunk.samples.count }
        #expect(total > CanonicalAudio.sampleCount(forSeconds: 1))
    }
}
