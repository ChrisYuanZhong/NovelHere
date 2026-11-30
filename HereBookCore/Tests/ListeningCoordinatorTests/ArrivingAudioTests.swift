import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Responses still arriving (PLAN 6.7 rule 5): played from their start while they arrive,
/// highlighted with provisional offsets, entered in the middle only at an entry point, and
/// cut short when the response was cut.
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

    @Test func anArrivingResponseIsEnteredInTheMiddleOnlyAtAnEntryPoint() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let estimates = [0.13, 1.9, 3.7].map { StoredPiece.SentenceOffset(time: $0, confidence: 0) }
        let id = UUID()
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3, offsets: estimates, id: id)]))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[2].sentence.range.lowerBound)))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 0)
        #expect(harness.queue.first?.cloudRun?.plan.startSample == 0)

        // Confirmed by the audio: entered there.
        let confirmed = [0.13, 1.9, 3.7].map { StoredPiece.SentenceOffset(time: $0, confidence: 0.9) }
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3, offsets: confirmed, id: id)], revision: 2))
        try await harness.coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[2].sentence.range.lowerBound))
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 2)
        #expect(harness.queue.first?.cloudRun?.plan.startSample == CanonicalAudio.sampleCount(forSeconds: 3.7))
    }

    @Test func aResponseCutShortEndsItsItemAndWhatFollowsIsAssembledAgain() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let id = UUID()
        let later = Fixture.piece(chapter, sentences: 3..<6)
        harness.pieces.add(later)
        harness.setAudio(Fixture.audio(chapter, stored: [later], arriving: [Fixture.arriving(chapter, sentences: 0..<3, id: id)]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.queue.compactMap(\.cloudRun?.pieceID) == [id, later.id])
        await harness.play(item: 0)
        let following = harness.queue[1].id

        // The response was cut; the part kept holds sentence 0 only, under the same id.
        var kept = Fixture.piece(chapter, sentences: 0..<1)
        kept.piece.id = id
        harness.pieces.add(kept)
        harness.renderer.clearCalls()
        await harness.publish(Fixture.audio(chapter, stored: [kept, later], revision: 2))
        #expect(harness.renderer.calls.contains(.truncate(following, 0)))
        #expect(harness.queue.first?.cloudRun?.plan.sentences == [0])
        #expect(harness.queue.count == 1)
        #expect(harness.coordinator.assembly.next == harness.sentence(0, 1))

        // The item ends at the cut; sentence 1 waits for the cloud.
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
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
