import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// Decision 85 (UPDATE 2): the download the listener waits for comes first. While playback
// waits for a sentence a request already in flight carries, no other request starts (the
// download's and the far-ahead buffer's included); nothing in flight is canceled or
// suspended. Every request carries a transport hint, set at send by its class (what the
// listener waits for `.awaited`, what is bought ahead `.ahead`, downloads `.background`)
// and moved while it runs to what the listener needs now (`rankFlights`): the piece played
// next `.awaited`, what the listener left `.background`.

@Suite struct AwaitedFlightTests {
    /// The download's first request carries the sentence the listener jumps to: no request
    /// for it, and the download sends nothing more until that audio is there and plays. The
    /// download runs meanwhile (a request is on its way): it does not say the connection is
    /// unreliable, which it is not.
    @Test func whileTheListenerWaitsForAudioInFlightNothingElseStarts() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let recorder = DownloadEventRecorder()
        await recorder.start(harness.scheduler)
        let demand = harness.downloadDemand(end: try await harness.position(after: 60))
        await harness.setDownload(demand)
        await harness.notePieces()
        let downloading = try #require(harness.piecesByRequest[0])
        #expect(harness.requests[0].request.priority == .background)
        let target = downloading.range.upperBound - 1
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: target)
        // The download's request is what the listener waits for now: its hint is raised.
        #expect(harness.provider.hint(of: 0) == .awaited)
        let before = harness.requests.count
        for _ in 0..<12 {
            await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: target)
            await harness.advance(by: 0.5)
        }
        #expect(harness.requests.count == before)
        #expect(await harness.scheduler.awaitsAudioInFlight)
        #expect(harness.provider.canceled.isEmpty)
        #expect(!recorder.waits.contains(.listeningFirst))

        // The audio arrives and plays: the download goes on.
        await harness.answer(0, with: Responses.whole(SchedulerHarness.audio(for: harness.requests[0].request), chunks: 3))
        for second in 1...6 {
            await harness.listen(.playing, at: target, stayed: Double(second), played: Double(second))
            await harness.advance(by: 1)
        }
        #expect(!(await harness.scheduler.awaitsAudioInFlight))
        #expect(harness.requests.count > before)
        #expect(harness.provider.canceled.isEmpty)
    }

    /// Waiting for a sentence nobody has asked for is not held: its request goes out.
    @Test func waitingForAHoleIsNotHeld() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.5)
        #expect(await harness.scheduler.awaitsAudioInFlight)       // now it is in flight
        #expect(harness.requests.count == 1)
    }

    /// The hint follows the class the request was planned at, decided in one place.
    @Test func theTransportHintFollowsTheClass() async throws {
        #expect(RequestStart.hint(for: .interactive) == .awaited)
        #expect(RequestStart.hint(for: .playback) == .ahead)
        #expect(RequestStart.hint(for: .download) == .background)

        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        #expect(harness.requests[0].request.priority == .awaited)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        for second in 1...4 {
            await harness.listen(.playing, at: 0, stayed: Double(second), played: Double(second))
            await harness.advance(by: 1)
        }
        try #require(harness.requests.count >= 2)
        #expect(harness.requests[1].request.priority == .ahead)
    }

    /// A jump elsewhere: the piece bought ahead at the old place goes on arriving (nothing
    /// is canceled) with the lowest hint, and the jump's first piece runs with the highest.
    @Test func theHintFollowsWhatTheListenerNeedsNow() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        for second in 1...4 {
            await harness.listen(.playing, at: 0, stayed: Double(second), played: Double(second))
            await harness.advance(by: 1)
        }
        try #require(harness.requests.count == 2)
        // Sent bought ahead; it is the piece played next.
        #expect(harness.requests[1].request.priority == .ahead)
        #expect(harness.provider.hint(of: 1) == .awaited)

        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, chapter: 1, generation: 2)
        for _ in 0..<4 where harness.requests.count < 3 { await harness.advance(by: 0.5) }
        try #require(harness.requests.count == 3)
        #expect(harness.provider.hint(of: 2) == .awaited)
        #expect(harness.provider.hint(of: 1) == .background)
        #expect(harness.provider.canceled.isEmpty)
    }
}
