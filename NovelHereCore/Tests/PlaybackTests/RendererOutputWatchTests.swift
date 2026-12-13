import Foundation
import ListeningContracts
import Playback
import Testing

/// An output that stops rendering while the renderer plays, with nothing to say so
/// (`OutputWatch`, PLAN 6.9): seen in the simulator when the Mac's output device changed.
/// Offline engine: the clock moves only when the test renders, the time the watch reads is
/// moved by the test, and the timed passes are run by it.
@Suite struct RendererOutputWatchTests {
    static let tolerance = CanonicalAudio.sampleCount(forSeconds: RendererLimits.positionToleranceSeconds)
    static let limit = EngineAudioRenderer.outputLossSeconds

    /// A timed pass that sees the clock where it is (as the device's timer does, at most a
    /// tenth of a second after any render), then the time a lost output takes to count, and
    /// a timed pass.
    private static func loseOutput(_ rig: OfflineRig, _ uptime: ManualUptime) async {
        await rig.renderer.runTimedPass()
        uptime.advance(by: limit)
        await rig.renderer.runTimedPass()
    }

    /// Playing, and the clock stood still for the limit with the engine saying it runs:
    /// `outputLost` for the diagnostics, then a new graph and `engineReset` with the
    /// position it had got to; the coordinator's answer plays on from there.
    @Test func aClockThatStandsStillWhilePlayingRebuildsTheGraph() async throws {
        let uptime = ManualUptime()
        let rig = await OfflineRig(uptime: uptime)
        let item = await rig.enqueue(Signal.ramp(0..<96_000))
        try await rig.renderer.play()
        _ = await rig.render(12_000)
        await rig.renderer.runTimedPass()

        // Just under the limit: nothing happens.
        uptime.advance(by: Self.limit - 0.1)
        await rig.renderer.runTimedPass()
        // Rendering again starts the limit over.
        _ = await rig.render(2_400)
        await rig.renderer.runTimedPass()
        uptime.advance(by: Self.limit - 0.1)
        await rig.renderer.runTimedPass()
        #expect(await rig.sawEvents([.started(item)]))
        var snapshot = await rig.renderer.snapshot()
        #expect(snapshot.isPlaying && snapshot.graphsBuilt == 1)

        // The limit: the output is lost.
        uptime.advance(by: 0.1)
        await rig.renderer.runTimedPass()
        let events = rig.events
        #expect(await eventually { events.values.count == 3 })
        #expect(events.values.dropLast().last == .outputLost(inARow: 1))
        guard case .engineReset(let last?) = events.values.last else {
            Issue.record("no engineReset: \(events.values)")
            return
        }
        #expect(last.item == item && abs(last.sample - 14_400) <= Self.tolerance)
        snapshot = await rig.renderer.snapshot()
        #expect(!snapshot.isPlaying && snapshot.items.isEmpty && snapshot.graphsBuilt == 2)
        #expect(await !rig.renderer.isEngineRunning)

        // The coordinator's answer: stop, enqueue from there, play, on the new graph.
        await rig.renderer.stop()
        let again = await rig.enqueue(Signal.ramp(last.sample..<last.sample + 24_000), startSample: last.sample)
        try await rig.renderer.play()
        let output = await rig.render(26_400)
        #expect(Run.runs(in: output) == [.ramp(first: last.sample, count: 24_000), .silence(2_400)])
        #expect(await rig.sawEvents([
            .started(item), .outputLost(inARow: 1), .engineReset(lastPosition: last), .started(again), .finished(again),
        ]))
        #expect(await rig.renderer.snapshot().graphsBuilt == 2)
    }

    /// The engine paused behind the renderer's back while playing, nothing posted (the iOS
    /// simulator's engine pauses itself when its output unit stops): as lost as an output
    /// whose engine says it runs, after the same limit, and the coordinator's answer plays
    /// on from there on a new graph.
    @Test func anEngineThatPausedItselfWhilePlayingRebuildsTheGraph() async throws {
        let uptime = ManualUptime()
        let rig = await OfflineRig(uptime: uptime)
        let item = await rig.enqueue(Signal.ramp(0..<96_000))
        try await rig.renderer.play()
        _ = await rig.render(12_000)
        await rig.renderer.runTimedPass()

        await rig.renderer.pauseEngineUnreported()
        #expect(await !rig.renderer.isEngineRunning)
        #expect(await rig.render(2_400).isEmpty)
        uptime.advance(by: Self.limit - 0.1)
        await rig.renderer.runTimedPass()
        #expect(await rig.renderer.snapshot().graphsBuilt == 1)

        // The limit: the output is lost, though the engine does not say it runs.
        uptime.advance(by: 0.1)
        await rig.renderer.runTimedPass()
        let events = rig.events
        #expect(await eventually { events.values.count == 3 })
        guard case .engineReset(let last?) = events.values.last else {
            Issue.record("no engineReset: \(events.values)")
            return
        }
        #expect(last.item == item && abs(last.sample - 12_000) <= Self.tolerance)
        #expect(await rig.renderer.snapshot().graphsBuilt == 2)

        await rig.renderer.stop()
        let again = await rig.enqueue(Signal.ramp(last.sample..<last.sample + 24_000), startSample: last.sample)
        try await rig.renderer.play()
        let output = await rig.render(26_400)
        #expect(Run.runs(in: output) == [.ramp(first: last.sample, count: 24_000), .silence(2_400)])
        #expect(await rig.sawEvents([
            .started(item), .outputLost(inARow: 1), .engineReset(lastPosition: last), .started(again), .finished(again),
        ]))
    }

    /// Paused, or before the first play, nothing is expected to render and nothing is
    /// watched; a play starts the limit over.
    @Test func pausedNothingIsWatchedAndAPlayStartsTheLimitOver() async throws {
        let uptime = ManualUptime()
        let rig = await OfflineRig(uptime: uptime)
        let item = await rig.enqueue(Signal.ramp(0..<48_000))
        uptime.advance(by: 10)
        await rig.renderer.runTimedPass()
        try await rig.renderer.play()
        _ = await rig.render(4_800)
        await rig.renderer.pause()
        uptime.advance(by: 60)
        await rig.renderer.runTimedPass()

        try await rig.renderer.play()
        uptime.advance(by: Self.limit - 0.1)
        await rig.renderer.runTimedPass()
        let output = await rig.render(4_800)
        #expect(Run.runs(in: output) == [.ramp(first: 4_800, count: 4_800)])
        #expect(await rig.sawEvents([.started(item)]))
        #expect(await rig.renderer.snapshot().graphsBuilt == 1)
    }

    /// The graph built for a lost output loses its output too, nothing rendered in between:
    /// the next play throws instead of starting a third graph, and leaves the renderer
    /// paused with what was queued. The play after that tries a new graph.
    @Test func aSecondLossWithNothingRenderedMakesThePlayThrowAndTheNextPlayTriesANewGraph() async throws {
        let uptime = ManualUptime()
        let rig = await OfflineRig(uptime: uptime)
        let first = await rig.enqueue(Signal.ramp(0..<48_000))
        try await rig.renderer.play()
        _ = await rig.render(4_800)
        await Self.loseOutput(rig, uptime)
        let events = rig.events
        #expect(await eventually { events.values.count == 3 })

        // The coordinator's answer; the new graph renders nothing either.
        await rig.renderer.stop()
        let second = await rig.enqueue(Signal.ramp(4_800..<48_000), startSample: 4_800)
        await rig.settle()
        try await rig.renderer.play()
        await rig.renderer.runTimedPass()
        await Self.loseOutput(rig, uptime)
        #expect(await eventually { events.values.count == 5 })
        #expect(await rig.renderer.snapshot().graphsBuilt == 3)

        await rig.renderer.stop()
        let third = await rig.enqueue(Signal.ramp(4_800..<48_000), startSample: 4_800)
        await rig.settle()
        await #expect(throws: RendererError.engineStartFailed(code: EngineAudioRenderer.outputLostCode)) {
            try await rig.renderer.play()
        }
        var snapshot = await rig.renderer.snapshot()
        #expect(!snapshot.isPlaying && snapshot.items.map(\.id) == [third])
        // No graph was started, nor kept for the next play.
        #expect(snapshot.graphsBuilt == 3)
        #expect(await !rig.renderer.isEngineRunning)

        // A later play builds a new graph, and it renders.
        try await rig.renderer.play()
        let output = await rig.render(4_800)
        #expect(Run.runs(in: output) == [.ramp(first: 4_800, count: 4_800)])
        snapshot = await rig.renderer.snapshot()
        #expect(snapshot.isPlaying && snapshot.graphsBuilt == 4)
        // Events reach the list through a stream and a consumer task, so wait for the
        // last one before reading the list: under load it can lag behind the renderer.
        #expect(await eventually { events.values.last == .started(third) })
        let resets = events.values.filter { if case .engineReset = $0 { true } else { false } }
        #expect(resets.count == 2)
        let losses = events.values.compactMap { if case .outputLost(let inARow) = $0 { inARow } else { nil } }
        #expect(losses == [1, 2])
        #expect(events.values.first == .started(first))
        #expect(!events.values.contains(.started(second)))
    }

    /// A lost output after which the new graph rendered counts as the first again: the
    /// renderer tries a new graph each time, as long as the graphs render in between.
    @Test func renderingInBetweenMakesTheNextLossTheFirst() async throws {
        let uptime = ManualUptime()
        let rig = await OfflineRig(uptime: uptime)
        await rig.enqueue(Signal.ramp(0..<96_000))
        try await rig.renderer.play()
        _ = await rig.render(4_800)
        let events = rig.events
        let resets: @Sendable () -> [RenderPosition?] = {
            events.values.compactMap { if case .engineReset(let last) = $0 { last } else { nil } }
        }
        for count in 1...3 {
            await Self.loseOutput(rig, uptime)
            #expect(await eventually { resets().count == count })
            guard resets().count == count, let last = resets().last ?? nil else {
                Issue.record("no engineReset: \(events.values)")
                return
            }
            await rig.renderer.stop()
            await rig.enqueue(Signal.ramp(last.sample..<96_000), startSample: last.sample)
            try await rig.renderer.play()
            #expect(await !rig.render(2_400).isEmpty)
            await rig.renderer.runTimedPass()
        }
        #expect(await rig.renderer.snapshot().graphsBuilt == 4)
        #expect(await rig.renderer.snapshot().isPlaying)
        // Each counts as the first: the diagnostics' count starts over.
        let losses = events.values.compactMap { if case .outputLost(let inARow) = $0 { inARow } else { nil } }
        #expect(losses == [1, 1, 1])
    }

    #if DEBUG
    /// The output lost behind the engine's back, and a Stop and a Play before anything
    /// noticed (as the reader did in the simulator): the start of that graph's player fails
    /// (`AudioGraph.debugLoseOutput`), and the play after the one that failed builds a new
    /// graph instead of failing on the same one until a relaunch.
    @Test func aPlayThatFailedLeavesNoGraphToStartAgain() async throws {
        let rig = await OfflineRig()
        let item = await rig.enqueue(Signal.ramp(0..<48_000))
        try await rig.renderer.play()
        _ = await rig.render(4_800)
        await rig.renderer.debugLoseOutput()
        #expect(await rig.render(2_400).isEmpty)
        await rig.renderer.pause()

        await #expect(throws: RendererError.self) { try await rig.renderer.play() }
        var snapshot = await rig.renderer.snapshot()
        #expect(!snapshot.isPlaying && snapshot.graphsBuilt == 1 && snapshot.items.map(\.id) == [item])
        #expect(await !rig.renderer.isEngineRunning)

        // The next play: a new graph, from where the output had got to.
        try await rig.renderer.play()
        let output = await rig.render(4_800)
        #expect(Run.runs(in: output) == [.ramp(first: 4_800, count: 4_800)])
        snapshot = await rig.renderer.snapshot()
        #expect(snapshot.isPlaying && snapshot.graphsBuilt == 2)
        #expect(await rig.sawEvents([.started(item)]))
    }

    @Test func theLaunchArgumentOfTheLostOutputHarness() {
        typealias Loss = EngineAudioRenderer.DebugOutputLoss
        #expect(Loss(argument: "3") == Loss(afterSeconds: 3, staysLost: false))
        #expect(Loss(argument: "0.5:stays") == Loss(afterSeconds: 0.5, staysLost: true))
        for bad in ["", "-1", "x", "3:", "3:stay", "3:stays:1", "inf", "nan"] {
            #expect(Loss(argument: bad) == nil, "\(bad)")
        }
    }
    #endif
}
