import Foundation
import ListeningContracts
import Playback
import Testing

/// A source that has not delivered: the underrun events, and playing a response that is
/// still arriving. Offline engine; "time" is rendered output.
@Suite struct RendererUnderrunTests {
    static let startUpFrames = RendererJoinTests.startUpFrames
    static let grace = CanonicalAudio.sampleCount(forSeconds: RendererLimits.stallGraceSeconds)

    @Test func anItemWithoutItsFirstAudioStallsThenStarts() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        try await rig.renderer.play()

        // Under the grace period of rendered silence: not a stall yet.
        _ = await rig.render(Self.grace - 1_024, settling: false)
        #expect(rig.events.values.isEmpty)
        _ = await rig.render(2_048, settling: false)
        #expect(await rig.sawEvents([.stalled(item)]))
        // It goes on waiting, and says so once.
        _ = await rig.render(24_000, settling: false)
        #expect(await rig.sawEvents([.stalled(item)]))

        source.feed(Signal.ramp(0..<12_000))
        source.finish()
        await rig.settle()
        let output = await rig.render(16_000)
        // The first audio of an item that stalled before it is `started`, not `recovered`.
        #expect(await rig.sawEvents([.stalled(item), .started(item), .finished(item)]))
        let runs = Run.runs(in: output)
        #expect(runs.count == 3 && runs[1] == .ramp(first: 0, count: 12_000), "\(runs)")
    }

    @Test func runningDryInTheMiddleStallsAndRecoversWithEverySampleOnce() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        source.feed(Signal.ramp(0..<12_000))
        #expect(await rig.waitForDelivery(of: item, samples: 12_000))
        try await rig.renderer.play()

        // All of it rendered, and less than the grace period of silence after it.
        var output = await rig.render(12_000 + Self.grace - 1_024, settling: false)
        #expect(await rig.sawEvents([.started(item)]))
        output += await rig.render(2_048, settling: false)
        #expect(await rig.sawEvents([.started(item), .stalled(item)]))
        output += await rig.render(12_000, settling: false)

        // The response delivers again: playback continues by itself.
        source.feed(Signal.ramp(12_000..<24_000))
        source.finish()
        #expect(await rig.waitForDelivery(of: item, samples: 24_000))
        output += await rig.render(16_000)
        #expect(await rig.sawEvents([.started(item), .stalled(item), .recovered(item), .finished(item)]))

        // Rendered silence during the underrun, never a sample twice or out of order.
        let runs = Run.runs(in: Array(output[Self.startUpFrames...]))
        #expect(runs.count == 4, "\(runs)")
        #expect(runs[0] == .ramp(first: Self.startUpFrames, count: 12_000 - Self.startUpFrames))
        #expect(runs[2] == .ramp(first: 12_000, count: 12_000))
    }

    @Test func aShortGapIsNotAStall() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        source.feed(Signal.ramp(0..<12_000))
        #expect(await rig.waitForDelivery(of: item, samples: 12_000))
        try await rig.renderer.play()
        _ = await rig.render(12_000 + Self.grace / 2, settling: false)
        source.feed(Signal.ramp(12_000..<24_000))
        source.finish()
        #expect(await rig.waitForDelivery(of: item, samples: 24_000))
        _ = await rig.render(16_000)
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
    }

    @Test func anItemMayEndWhileStalled() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        let next = await rig.enqueue(Signal.ramp(0..<2_400))
        try await rig.renderer.play()
        _ = await rig.render(Self.grace + 1_024, settling: false)
        #expect(await rig.sawEvents([.stalled(item)]))
        // The response ends without ever bringing audio: the queue moves on.
        source.finish()
        await rig.settle()
        _ = await rig.render(6_000)
        #expect(await rig.sawEvents([.stalled(item), .finished(item), .started(next), .finished(next)]))
    }

    @Test func nothingStallsWhilePausedOrWithAnEmptyQueue() async throws {
        let rig = await OfflineRig()
        try await rig.renderer.play()
        _ = await rig.render(24_000, settling: false)
        await rig.renderer.pause()
        await rig.enqueue(GrowingSource())
        _ = await rig.render(24_000, settling: false)
        #expect(rig.events.values.isEmpty)
    }

    @Test func aResponseThatIsStillArrivingIsPlayedFromItsStart() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource(startSample: 5_000)
        let item = await rig.enqueue(source)
        try await rig.renderer.play()

        // A tenth of a second arrives for every tenth of a second played, just ahead of
        // the output: the item plays from its first sample and never waits.
        var output: [Float] = []
        var fed = 0
        for _ in 0..<20 {
            source.feed(Signal.ramp(5_000 + fed..<5_000 + fed + 2_400))
            fed += 2_400
            #expect(await rig.waitForDelivery(of: item, samples: fed))
            if fed >= 4_800 { output += await rig.render(2_400, settling: false) }
        }
        #expect(await rig.sawEvents([.started(item)]))
        source.finish()
        await rig.settle()
        output += await rig.render(6_000)

        #expect(Array(output[Self.startUpFrames..<48_000]) == Signal.ramp(5_000 + Self.startUpFrames..<53_000))
        #expect(output[48_000...].allSatisfy { $0 == 0 })
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
    }

    @Test func playingWithAnEmptyQueueStartsWhatIsEnqueuedByItself() async throws {
        let rig = await OfflineRig()
        try await rig.renderer.play()
        #expect(await rig.renderer.isEngineRunning)
        let silence = await rig.render(12_000, settling: false)
        #expect(silence.count == 12_000 && silence.allSatisfy { $0 == 0 })
        let item = await rig.enqueue(Signal.ramp(0..<6_000))
        let output = await rig.render(9_600)
        #expect(Run.runs(in: output).contains(.ramp(first: 0, count: 6_000)))
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
        // The end of the last item does not change the mode either.
        #expect(await rig.renderer.snapshot().isPlaying)
    }
}
