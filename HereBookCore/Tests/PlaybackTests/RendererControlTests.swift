import Foundation
import ListeningContracts
import Playback
import Testing

/// Position, the output level, events and a rebuilt graph. Offline engine.
@Suite struct RendererControlTests {
    static let startUpFrames = RendererJoinTests.startUpFrames
    static let tolerance = CanonicalAudio.sampleCount(forSeconds: RendererLimits.positionToleranceSeconds)

    // MARK: Position

    @Test func positionFollowsTheRenderedSampleAcrossAJoin() async throws {
        let rig = await OfflineRig()
        let first = await rig.enqueue(Signal.ramp(0..<30_000))
        let second = await rig.enqueue(Signal.ramp(50_000..<80_000), startSample: 50_000)
        // Paused with the audio in hand: the position is where play begins.
        await rig.settle()
        #expect(await rig.renderer.position() == RenderPosition(item: first, sample: 0))
        try await rig.renderer.play()

        var rendered = 0
        var worst = 0
        var last: RenderPosition?
        while rendered < 58_000 {
            rendered += await rig.render(1_000).count
            let position = try #require(await rig.renderer.position())
            // At 1x the frame being rendered is the sample of the same index: first of
            // the first item, then of the second, on that item's own timeline.
            let expected = rendered < 30_000
                ? RenderPosition(item: first, sample: rendered)
                : RenderPosition(item: second, sample: 50_000 + rendered - 30_000)
            if position.item == expected.item {
                worst = max(worst, abs(position.sample - expected.sample))
            } else {
                // Within the tolerance of the join the neighboring item is acceptable.
                #expect(abs(rendered - 30_000) <= Self.tolerance)
            }
            if let last, last.item == position.item { #expect(position.sample >= last.sample) }
            if let last, last.item == second { #expect(position.item == second) }
            last = position
        }
        #expect(worst <= Self.tolerance, "worst error \(worst) samples")
        // Measured: the model is off by the phase of the unit's 512-sample blocks at most.
        #expect(worst <= 512, "worst error \(worst) samples")
        _ = await rig.render(4_000)
        #expect(await rig.renderer.position() == nil)
    }

    // Up to 2x, the end of `PlaybackRate.range` (it was 3x).
    @Test(arguments: [0.5, 2.0])
    func positionIsOnTheItemsOwnTimelineAtEverySpeed(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        let item = await rig.enqueue(Signal.sine(count: 96_000))
        try await rig.renderer.play()
        var rendered = 0
        var worst = 0
        while Double(rendered) * rate < 84_000 {
            rendered += await rig.render(2_000).count
            let position = try #require(await rig.renderer.position())
            #expect(position.item == item)
            worst = max(worst, abs(position.sample - Int(Double(rendered) * rate)))
        }
        // `rendered` frames of output are `rendered x rate` samples of the item.
        #expect(worst <= Self.tolerance, "worst error \(worst) samples at \(rate)x")
    }

    @Test func positionIsRightAfterASeekAndUnknownBeforeTheFirstChunk() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.ramp(0..<48_000))
        try await rig.renderer.play()
        _ = await rig.render(12_000)
        await rig.renderer.stop()
        #expect(await rig.renderer.position() == nil)

        // The source has not said where it starts yet: no position rather than a wrong one.
        let source = GrowingSource(startSample: 100_000)
        let item = await rig.enqueue(source)
        #expect(await rig.renderer.position() == nil)
        source.feed(Signal.ramp(100_000..<124_000))
        #expect(await rig.waitForDelivery(of: item, samples: 24_000))
        #expect(await rig.renderer.position() == RenderPosition(item: item, sample: 100_000))

        let output = await rig.render(12_000, settling: false)
        let position = try #require(await rig.renderer.position())
        let audible = try #require(output.last.flatMap(Signal.rampIndex))
        #expect(position.item == item)
        #expect(abs(position.sample - audible) <= 512)
    }

    // MARK: Output level

    @Test func theOutputGainFadesOutOverRenderedOutputWithoutAStep() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.constant(0.5, count: 96_000))
        try await rig.renderer.play()
        var output = await rig.render(12_000)
        #expect(output[Self.startUpFrames...].allSatisfy { $0 == 0.5 })

        // Half a second of fade: the call returns at once, the level follows the render.
        await rig.renderer.setOutputGain(0, rampSeconds: 0.5)
        #expect(await rig.renderer.snapshot().outputGain == 1)
        output = await rig.render(18_000)
        #expect(zip(output, output.dropFirst()).allSatisfy { $1 <= $0 })
        #expect(abs(output[6_000] - 0.25) < 0.03)
        #expect(output[..<11_000].allSatisfy { $0 > 0 })
        #expect(output[13_000...].allSatisfy { $0 == 0 })
        // A linear fade of 0.5 over 12,000 frames steps 0.00004 a frame; nothing coarser
        // than a few of those.
        let largestStep = zip(output, output.dropFirst()).map { $0 - $1 }.max() ?? 1
        #expect(largestStep < 0.0005, "largest step \(largestStep)")
        #expect(await rig.renderer.snapshot().outputGain == 0)

        // Then pause, and the level is put back for the next play.
        await rig.renderer.pause()
        await rig.renderer.setOutputGain(1, rampSeconds: 0)
        try await rig.renderer.play()
        output = await rig.render(4_800)
        #expect(output[1_024...].allSatisfy { $0 == 0.5 })
    }

    @Test func theOutputGainIsClampedAndOutlivesStopAndItems() async throws {
        let rig = await OfflineRig()
        await rig.renderer.setOutputGain(7, rampSeconds: 0)
        #expect(await rig.renderer.snapshot().outputGain == 1)
        await rig.renderer.setOutputGain(-1, rampSeconds: 0)
        #expect(await rig.renderer.snapshot().outputGain == 0)
        await rig.renderer.setOutputGain(.nan, rampSeconds: 0)
        #expect(await rig.renderer.snapshot().outputGain == 0)

        await rig.renderer.setOutputGain(0.5, rampSeconds: 0)
        await rig.enqueue(Signal.constant(0.5, count: 6_000))
        try await rig.renderer.play()
        var output = await rig.render(6_000)
        #expect(output[Self.startUpFrames...].allSatisfy { $0 == 0.25 })
        await rig.renderer.stop()
        // On top of the next item's own gain.
        await rig.enqueue(Signal.constant(0.5, count: 12_000), gain: 0.5)
        output = await rig.render(12_000)
        #expect(output[(Self.startUpFrames + 2_400)...].allSatisfy { $0 == 0.125 })
    }

    @Test func pausedTheOutputGainIsSetAtOnceAndAPauseEndsARamp() async throws {
        let rig = await OfflineRig()
        // Nothing is audible: no ramp to wait for.
        await rig.renderer.setOutputGain(0.25, rampSeconds: 5)
        #expect(await rig.renderer.snapshot().outputGain == 0.25)

        await rig.enqueue(Signal.constant(0.5, count: 48_000))
        try await rig.renderer.play()
        _ = await rig.render(6_000)
        await rig.renderer.setOutputGain(1, rampSeconds: 5)
        _ = await rig.render(2_400)
        let onTheWay = await rig.renderer.snapshot().outputGain
        #expect(onTheWay > 0.25 && onTheWay < 0.4)
        await rig.renderer.pause()
        #expect(await rig.renderer.snapshot().outputGain == 1)
    }

    // MARK: Events

    @Test func everySubscriberGetsEveryEventSentAfterItSubscribed() async throws {
        let rig = await OfflineRig()
        let first = await rig.enqueue(Signal.ramp(0..<6_000))
        try await rig.renderer.play()
        _ = await rig.render(2_400)
        #expect(await rig.sawEvents([.started(first)]))

        // A second subscriber, later: it gets what is sent from now on, all of it.
        let late = Collected<RendererEvent>()
        let lateStream = await rig.renderer.events()
        let consumer = Task {
            for await event in lateStream { late.append(event) }
        }
        let second = await rig.enqueue(Signal.ramp(6_000..<12_000), startSample: 6_000)
        _ = await rig.render(12_000)
        let tail: [RendererEvent] = [.finished(first), .started(second), .finished(second)]
        #expect(await rig.sawEvents([.started(first)] + tail))
        #expect(await eventually { late.values == tail })

        // A consumer that goes away is forgotten; the other one is not disturbed.
        #expect(await rig.renderer.snapshot().subscriberCount == 2)
        consumer.cancel()
        #expect(await eventually { await rig.renderer.snapshot().subscriberCount == 1 })
        let third = await rig.enqueue(Signal.ramp(0..<2_400))
        _ = await rig.render(6_000)
        #expect(await rig.sawEvents([.started(first)] + tail + [.started(third), .finished(third)]))
        #expect(late.values == tail)
    }

    // MARK: A new graph

    @Test func rebuildEmptiesTheQueuePausesAndKeepsSpeedAndLevel() async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(2)
        await rig.renderer.setOutputGain(0.5, rampSeconds: 0)
        let item = await rig.enqueue(Signal.sine(count: 96_000))
        try await rig.renderer.play()
        _ = await rig.render(12_000)

        // Media services were reset: the coordinator asks for a new graph.
        await rig.renderer.rebuild()
        let events = rig.events
        #expect(await eventually { events.values.count == 2 })
        guard case .engineReset(let last?) = rig.events.values.last else {
            Issue.record("no engineReset: \(rig.events.values)")
            return
        }
        // Twelve thousand frames at 2x: a second of the item.
        #expect(last.item == item && abs(last.sample - 24_000) <= Self.tolerance)
        #expect(await rig.renderer.position() == nil)
        #expect(await !rig.renderer.isEngineRunning)
        #expect(await rig.render(2_400).isEmpty)
        let snapshot = await rig.renderer.snapshot()
        #expect(!snapshot.isPlaying && snapshot.items.isEmpty)
        #expect(snapshot.rate == 2 && snapshot.outputGain == 0.5)

        // The coordinator's answer: stop, enqueue from there, play. Speed and level are
        // those of before on the new graph.
        await rig.renderer.stop()
        let again = await rig.enqueue(Signal.sine(count: 48_000))
        #expect(await rig.render(2_400).isEmpty)
        try await rig.renderer.play()
        var output = await rig.render(6_000)
        // The position is right on the new graph too: 6,000 frames at 2x.
        let position = try #require(await rig.renderer.position())
        #expect(position.item == again && abs(position.sample - 12_000) <= Self.tolerance)
        output += await rig.render(24_000)
        #expect(abs(RendererJoinTests.soundingFrames(output) - 24_000) <= 720)
        // A sine of amplitude 0.5 at half the level: an RMS of 0.25 / sqrt 2.
        let power = output[4_800..<19_200].reduce(0) { $0 + Double($1) * Double($1) } / 14_400
        #expect(abs(power.squareRoot() - 0.1768) < 0.018, "RMS \(power.squareRoot())")
        #expect(await rig.sawEvents([.started(item), .engineReset(lastPosition: last), .started(again), .finished(again)]))
    }

    @Test func anEngineConfigurationChangeRebuildsTheGraph() async throws {
        let rig = await OfflineRig()
        let item = await rig.enqueue(Signal.ramp(0..<48_000))
        try await rig.renderer.play()
        _ = await rig.render(6_000)
        // The route changed to other hardware: the engine says so and has stopped.
        await rig.renderer.postConfigurationChange()
        let events = rig.events
        #expect(await eventually { events.values.count == 2 })
        guard case .engineReset(let last?) = rig.events.values.last else {
            Issue.record("no engineReset: \(rig.events.values)")
            return
        }
        #expect(last.item == item && abs(last.sample - 6_000) <= Self.tolerance)
        #expect(await !rig.renderer.snapshot().isPlaying)
        #expect(await rig.renderer.position() == nil)

        // A rebuild with nothing queued reports no position.
        await rig.renderer.rebuild()
        #expect(await eventually { events.values.last == .engineReset(lastPosition: nil) && events.values.count == 3 })
    }

    @Test func aGraphThatCannotBeBuiltMakesPlayThrowAndStayPaused() async throws {
        // The engine refuses a render quantum of no frames with an error (-10851).
        let renderer = EngineAudioRenderer(offlineMaximumFrameCount: 0)
        await #expect(throws: RendererError.graphUnavailable(code: -10_851)) { try await renderer.prepare() }
        await renderer.enqueue(RenderItem(source: InMemoryPCMSource(PCMChunk(samples: Signal.ramp(0..<2_400)))))
        await #expect(throws: RendererError.graphUnavailable(code: -10_851)) { try await renderer.play() }
        #expect(await !renderer.snapshot().isPlaying)
        #expect(await !renderer.isEngineRunning)
        // Nothing traps on a renderer without a graph.
        await renderer.setRate(2)
        await renderer.setOutputGain(0.5, rampSeconds: 1)
        await renderer.pause()
        await renderer.stop()
        await renderer.rebuild()
        #expect(await renderer.position() == nil)
    }
}
