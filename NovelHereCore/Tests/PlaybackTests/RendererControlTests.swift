import Foundation
import ListeningContracts
import Playback
import Testing

/// Position, the output level, events and a rebuilt graph. Offline engine.
@Suite struct RendererControlTests {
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
            // The frame being rendered is the sample of the same index: first of the first
            // item, then of the second, on that item's own timeline.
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
        // Nothing lies between the player node and the output: the position is exact.
        #expect(worst == 0, "worst error \(worst) samples")
        _ = await rig.render(4_000)
        #expect(await rig.renderer.position() == nil)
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
        #expect(output.allSatisfy { $0 == 0.5 })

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

    /// Book Volume (decision 151): the level follows the decibels, and a loud voice made
    /// louder stays within full scale. Without it the audio passes untouched.
    @Test func aBoostChangesTheLevelAndLimitsThePeaks() async throws {
        func peak(of amplitude: Float, boost: Double?) async throws -> Float {
            let rig = await OfflineRig()
            await rig.renderer.setBoost(boost)
            await rig.enqueue(Signal.sine(amplitude: amplitude, count: 48_000))
            try await rig.renderer.play()
            let output = await rig.render(36_000)
            #expect(output.count == 36_000)
            // Past the limiter's start.
            return output[24_000...].map(abs).max() ?? 0
        }
        func decibels(_ level: Float, over reference: Float) -> Float { 20 * log10(level / reference) }

        let plain = try await peak(of: 0.1, boost: nil)
        #expect(abs(plain - 0.1) < 0.001)
        #expect(abs(decibels(try await peak(of: 0.1, boost: 0), over: plain)) < 0.1)
        #expect(abs(decibels(try await peak(of: 0.1, boost: 12), over: plain) - 12) < 0.2)
        #expect(abs(decibels(try await peak(of: 0.1, boost: -12), over: plain) + 12) < 0.2)
        // 12 dB is about 4 times the level: each of these would pass full scale.
        for amplitude: Float in [0.3, 0.5, 0.8] {
            #expect(try await peak(of: amplitude, boost: 12) <= 1)
        }
    }

    /// Play with Other Apps switched and Book Volume dragged while the book is heard: the
    /// audio goes on where it is, on the same graph.
    @Test func aBoostSetWhilePlayingKeepsTheGraph() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.sine(amplitude: 0.1, count: 144_000))
        try await rig.renderer.play()
        _ = await rig.render(24_000)
        let graphs = await rig.renderer.snapshot().graphsBuilt
        await rig.renderer.setBoost(0)
        await rig.renderer.setBoost(6)
        await rig.renderer.setBoost(.nan)
        let output = await rig.render(48_000)
        #expect(output.count == 48_000)
        let level = output[24_000...].map(abs).max() ?? 0
        #expect(abs(20 * log10(level / 0.1) - 6) < 0.2)
        #expect(await rig.renderer.snapshot().graphsBuilt == graphs)
        // Turned off: the book's own level again, untouched.
        await rig.renderer.setBoost(nil)
        let plain = await rig.render(48_000)
        #expect(plain.count == 48_000)
        #expect(abs((plain[24_000...].map(abs).max() ?? 0) - 0.1) < 0.001)
        #expect(await rig.renderer.snapshot().graphsBuilt == graphs)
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
        // A level set before the graph exists reaches the new mixer over its first render
        // quantum, as every change of the level does.
        #expect(output[OfflineRig.quantum...].allSatisfy { $0 == 0.25 })
        await rig.renderer.stop()
        // On top of the next item's own gain.
        await rig.enqueue(Signal.constant(0.5, count: 12_000), gain: 0.5)
        output = await rig.render(12_000)
        #expect(output[2_400...].allSatisfy { $0 == 0.125 })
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

    // MARK: The device's timer

    /// On a device a timer runs the passes: when the clock makes the head's next event due,
    /// at least every `tickInterval`, and every `rampTickInterval` while the level moves
    /// (it was every 20 ms for the whole session, also for hours in the background).
    @Test func theTimerWaitsForWhatIsDueAtMostATenthOfASecond() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.ramp(0..<12_000))
        await rig.settle()
        #expect(await rig.renderer.nextTickDelay() == EngineAudioRenderer.tickInterval)
        try await rig.renderer.play()
        _ = await rig.render(6_000)
        // The item ends a quarter of a second ahead: a tenth of a second, then look again.
        #expect(await rig.renderer.nextTickDelay() == EngineAudioRenderer.tickInterval)
        _ = await rig.render(4_000)
        // Its `finished` is due in 2,000 samples.
        #expect(await rig.renderer.nextTickDelay() == .seconds(2_000.0 / 24_000) + EngineAudioRenderer.dueSlack)
        await rig.renderer.setOutputGain(0.5, rampSeconds: 1)
        #expect(await rig.renderer.nextTickDelay() == EngineAudioRenderer.rampTickInterval)
        // The ramp is over after a second of output, and the queue is empty.
        _ = await rig.render(26_000)
        #expect(await rig.renderer.nextTickDelay() == EngineAudioRenderer.tickInterval)
    }

    @Test func theTimerWakesForTheEndOfAStallsGrace() async throws {
        let rig = await OfflineRig()
        let item = await rig.enqueue(GrowingSource())
        try await rig.renderer.play()
        _ = await rig.render(4_800, settling: false)
        // `stalled` is due after 6,000 samples of silence: 1,200 more.
        #expect(await rig.renderer.nextTickDelay() == .seconds(1_200.0 / 24_000) + EngineAudioRenderer.dueSlack)
        _ = await rig.render(2_400, settling: false)
        #expect(await rig.sawEvents([.stalled(item)]))
        // Stalled, only audio can change anything.
        #expect(await rig.renderer.nextTickDelay() == EngineAudioRenderer.tickInterval)
    }

    // MARK: A new graph

    @Test func rebuildEmptiesTheQueuePausesAndKeepsTheLevel() async throws {
        let rig = await OfflineRig()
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
        #expect(last.item == item && abs(last.sample - 12_000) <= Self.tolerance)
        #expect(await rig.renderer.position() == nil)
        #expect(await !rig.renderer.isEngineRunning)
        #expect(await rig.render(2_400).isEmpty)
        let snapshot = await rig.renderer.snapshot()
        #expect(!snapshot.isPlaying && snapshot.items.isEmpty)
        #expect(snapshot.outputGain == 0.5)

        // The coordinator's answer: stop, enqueue from there, play. The level is that of
        // before on the new graph.
        await rig.renderer.stop()
        let again = await rig.enqueue(Signal.sine(count: 48_000))
        #expect(await rig.render(2_400).isEmpty)
        try await rig.renderer.play()
        var output = await rig.render(6_000)
        // The position is right on the new graph too.
        let position = try #require(await rig.renderer.position())
        #expect(position.item == again && abs(position.sample - 6_000) <= Self.tolerance)
        output += await rig.render(48_000)
        #expect(abs(RendererJoinTests.soundingFrames(output) - 48_000) <= 720)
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
        await renderer.setOutputGain(0.5, rampSeconds: 1)
        await renderer.pause()
        await renderer.stop()
        await renderer.rebuild()
        #expect(await renderer.position() == nil)
    }
}
