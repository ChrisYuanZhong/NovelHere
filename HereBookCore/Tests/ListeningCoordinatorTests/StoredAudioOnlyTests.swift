import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Decision 83: a cloud piece plays only once its whole answer has arrived and been kept.
/// The scheduler's `ChapterAudio` holds stored pieces only, so a piece in flight for the
/// playhead is missing audio: nothing is queued for it, and once it is stored it is entered
/// at the sentence playback waits at.
@MainActor @Suite struct StoredAudioOnlyTests {
    @Test func aPieceInFlightIsNotQueuedAndOnceStoredIsEnteredAtTheSentenceWaitedAt() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        // The piece for sentences 2-5 is in flight: the chapter's audio does not have it.
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.queue.count == 1)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.queue.isEmpty)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        // Republishing what is stored (a piece of another chapter was kept, say) changes
        // nothing: still nothing to play.
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2)], revision: 2))
        #expect(harness.queue.isEmpty)

        // Stored whole: entered at its start, the sentence waited at.
        let piece = Fixture.piece(chapter, sentences: 2..<6)
        harness.pieces.add(piece)
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), piece], revision: 3))
        let run = try #require(harness.queue.first?.cloudRun)
        #expect(run.pieceID == piece.piece.id)
        #expect(run.plan.sentences == [2, 3, 4, 5])
        #expect(run.plan.firstEntry == 0)
        #expect(run.plan.fadeInSamples == 0)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.highlighted == harness.sentence(0, 2))
    }

    /// A stored item whose source throws (a read or a decode that failed, the piece
    /// removed) goes on from the start of the sentence it was in: what was cut off is heard
    /// again from its start, nothing is passed over.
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
}
