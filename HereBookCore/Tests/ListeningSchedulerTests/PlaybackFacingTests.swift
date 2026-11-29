import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// What the coordinator reads: events, `ChapterAudio` while a response arrives, the hand-off
// from the on-device voice, and what retention leaves.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct EventTests {
    /// `events()`: the latest `.link` and `.buffer` first, then everything after.
    @Test func aNewReaderGetsTheLatestLinkAndBufferFirst() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        let stream = await harness.scheduler.events()
        var iterator = stream.makeAsyncIterator()
        guard case .link(let link) = await iterator.next(), case .buffer = await iterator.next() else {
            Issue.record("the stream does not start with the latest link and buffer")
            return
        }
        #expect(link.activeConfigID == "a")

        await harness.answer(0, with: [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))])
        guard case .audio(let audio) = await iterator.next() else {
            Issue.record("no audio event for the arriving response")
            return
        }
        #expect(audio.arriving.count == 1)
    }

    /// Rule 5: a response is played from its start while it arrives; when it ends the piece
    /// is in its voice's coverage under the same id.
    @Test func anArrivingResponseIsPlayableAndThenStored() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        let events = Responses.whole(Fixture.audio, chunks: 4)
        await harness.answer(0, with: Array(events.prefix(3)))
        let arriving = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        guard case .arriving(let index, let entry) = arriving.source(forSentence: 1) else {
            Issue.record("the arriving response is not playable")
            return
        }
        #expect(entry == 1)
        let piece = arriving.arriving[index]
        #expect(piece.spokenSentences == [0, 1])
        #expect(piece.provisionalOffsets?.count == 2)          // refreshed as audio arrived
        #expect((try await piece.bytes.read(at: 0, maxLength: 10)).count == 10)

        await harness.answer(0, with: Array(events.dropFirst(3)))
        let stored = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(stored.arriving.isEmpty)
        #expect(stored.voices.first?.coverage.location(covering: 0)?.pieceID == piece.pieceID)
        #expect(stored.revision > arriving.revision)
    }
}

@Suite struct HandoffTests {
    /// PLAN 6.7 hand-off: with the on-device voice speaking, the cloud piece starts at a
    /// sentence ahead of it, at most 80 characters; when the voice reaches that sentence
    /// before the audio arrives, the target is re-set once, further ahead.
    @Test func theHandOffPieceIsAimedAheadOfTheOnDeviceVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        func local(at sentence: Int) -> ListeningActivity {
            .localVoice(LocalVoicePlayhead(
                sentence: SentencePosition(chapterIndex: 0, sentenceIndex: sentence), remainingSeconds: 1,
                secondsPerCharacter: 0.2))
        }
        await harness.listen(local(at: 10), at: 10)
        await harness.advance(by: 0.6)
        let first = try #require(await harness.piece(of: 0))
        #expect(first.range.lowerBound > 10)
        #expect(harness.requests[0].request.text.count <= 80)

        // The voice reaches the target; the piece has not arrived.
        await harness.listen(local(at: first.range.lowerBound), at: first.range.lowerBound)
        await harness.answer(0, with: Responses.noAnswer())
        await harness.advance(by: 20)
        await harness.listen(local(at: first.range.lowerBound), at: first.range.lowerBound)
        await harness.advance(by: 1)
        let retarget = try #require(await harness.piece(of: 1))
        #expect(retarget.range.lowerBound > first.range.lowerBound)
    }
}

@Suite struct RetentionTests {
    /// PLAN 6.3: after pieces are stored, audio behind the playhead beyond the behind
    /// setting goes (here: none kept behind, no resume reserve).
    @Test func audioBehindThePlayheadIsEvictedAfterPiecesAreStored() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let settings = SchedulerSettings(buffer: BufferSettings(aheadMinutes: 2, behind: .audioMinutes(0), resumeReserveSeconds: 0))
        await harness.start(settings: settings)
        let sim = ListeningSimulation(harness: harness, rate: 1.5)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 30)
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.voices.first?.coverage.isCovered(0) == true)
        await sim.seek(to: SentencePosition(chapterIndex: 0, sentenceIndex: 70))
        await sim.run(for: 90)
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.voices.first?.coverage.isCovered(0) == false)
        #expect(sim.playhead.chapterIndex == 0 && sim.playhead.sentenceIndex > 70)
        #expect(audio.voices.first?.coverage.isCovered(sim.playhead.sentenceIndex) == true)
    }
}
