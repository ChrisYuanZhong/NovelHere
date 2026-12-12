import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Playback
import Testing

/// The output lost behind the engine's back while the on-device voice reads, as the
/// simulator's was when the Mac's output device changed: the engine said it ran, its clock
/// stood still, no event came, and the app showed "playing" over silence until a relaunch.
/// Through the facade: the renderer's output watch (PLAN 6.9) and the coordinator's answer
/// to `engineReset` (PLAN 7).
@MainActor @Suite(.serialized) struct LostOutputTests {
    /// The on-device voice reading from the start of the book, past its first sentence.
    private func reading() async throws -> ServicesRig {
        let rig = ServicesRig(watchesOutput: true)
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        #expect(try await rig.services.coordinator.play() == .onDeviceVoice)
        #expect(await rig.run(until: { (rig.snapshot.sentence?.sentenceIndex ?? 0) >= 1 }, limit: 30))
        return rig
    }

    private func graphsBuilt(_ rig: ServicesRig) async -> Int {
        await rig.renderer.snapshot().graphsBuilt
    }

    /// The highlight has moved past `sentence`.
    private func isPast(_ sentence: HighlightedSentence, _ rig: ServicesRig) -> Bool {
        rig.snapshot.sentence.map { SentencePosition($0) > SentencePosition(sentence) } ?? false
    }

    /// Lost once: a new graph, and the voice reads on from the sentence that was playing,
    /// with no Stop and no relaunch.
    @Test func aLostOutputReadsOnFromTheSentenceThatWasPlaying() async throws {
        let rig = try await reading()
        defer { rig.removeFiles() }
        let atLoss = try #require(rig.snapshot.sentence)
        let renders = rig.voices.renders.count

        rig.outputIsLost = true
        // Just under the limit: nothing happens yet.
        await rig.run(for: EngineAudioRenderer.outputLossSeconds - 0.25)
        #expect(await graphsBuilt(rig) == 1)
        #expect(rig.snapshot.sentence == atLoss)
        // At the limit: a new graph, on which the output renders again.
        #expect(await rig.run(until: { await self.graphsBuilt(rig) == 2 }, limit: 1))
        rig.outputIsLost = false
        #expect(rig.snapshot.lastError == nil)
        // The sentence that was playing is spoken again, from its start.
        await rig.run(for: 0.25)
        #expect(rig.snapshot.state == .onDeviceVoice, "\(rig.states.suffix(4))")
        #expect(rig.snapshot.sentence == atLoss)
        let spoken = rig.voices.renders
        #expect(spoken.dropFirst(renders).contains { spoken.prefix(renders).contains($0) })

        #expect(await rig.run(until: { isPast(atLoss, rig) }, limit: 30))
        #expect(rig.snapshot.state == .onDeviceVoice)
        #expect(EndToEndTests.isInOrder(rig.highlights))
        #expect(await graphsBuilt(rig) == 2)
    }

    /// Lost for good: one new graph is tried, it renders nothing either, and playback pauses
    /// with the error instead of showing "playing" over silence. The next Play starts a
    /// graph that was never lost and reads on from the sentence that was playing.
    @Test func anOutputThatStaysLostPausesWithTheErrorAndPlayReadsOn() async throws {
        let rig = try await reading()
        defer { rig.removeFiles() }
        let atLoss = try #require(rig.snapshot.sentence)

        rig.outputIsLost = true
        #expect(await rig.run(until: { rig.snapshot.state == .paused }, limit: 10))
        #expect(rig.snapshot.lastError == .renderer(.engineStartFailed(code: EngineAudioRenderer.outputLostCode)))
        // Two graphs lost; the one built for the second reset was thrown away when the
        // play was refused, and the audio queued since has a new one, not started.
        let built = await graphsBuilt(rig)
        #expect(built == 4, "\(built)")
        await rig.run(for: 10)
        #expect(rig.snapshot.state == .paused)
        let later = await graphsBuilt(rig)
        #expect(later == built, "\(later)")
        #expect(rig.snapshot.sentence == atLoss)

        // The output is back: Play reads on, on a new graph.
        rig.outputIsLost = false
        #expect(try await rig.services.coordinator.play() == .onDeviceVoice)
        #expect(rig.snapshot.lastError == nil)
        #expect(await rig.run(until: { isPast(atLoss, rig) }, limit: 30))
        #expect(rig.snapshot.state == .onDeviceVoice)
        #expect(await graphsBuilt(rig) == 4)
        #expect(await rig.renderer.snapshot().isPlaying)
    }

    /// An engine the system stopped and said so (an interruption) is not a lost output,
    /// however long the interruption lasts: the coordinator pauses the renderer at once, so
    /// the watch stops, and the end of the interruption reads on on the same graph.
    @Test func anInterruptionIsNotALostOutputHoweverLongItLasts() async throws {
        let rig = try await reading()
        defer { rig.removeFiles() }
        let atStop = try #require(rig.snapshot.sentence)

        await rig.renderer.pauseEngineUnreported()
        await rig.services.coordinator.handle(.interruptionBegan())
        await rig.run(for: EngineAudioRenderer.outputLossSeconds * 5)
        #expect(rig.snapshot.state != .onDeviceVoice, "\(rig.states.suffix(4))")
        #expect(await graphsBuilt(rig) == 1)
        #expect(rig.snapshot.lastError == nil)

        await rig.services.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(await rig.run(until: { isPast(atStop, rig) }, limit: 30))
        #expect(rig.snapshot.state == .onDeviceVoice)
        #expect(await graphsBuilt(rig) == 1)
        #expect(await rig.renderer.isEngineRunning)
    }
}
