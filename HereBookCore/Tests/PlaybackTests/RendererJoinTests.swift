import Foundation
import ListeningContracts
import Playback
import Testing

/// What comes out of the graph, sample by sample: joins, the start-up of the time-pitch
/// unit, pause and resume, speed. Offline engine, no audio hardware.
@Suite struct RendererJoinTests {
    /// Frames the time-pitch unit shapes after the graph was built or flushed (measured:
    /// 767). From here on the output at 1x is the source, bit for bit.
    static let startUpFrames = 768

    @Test func twoItemsJoinWithNoMissingAndNoRepeatedSample() async throws {
        let rig = await OfflineRig()
        let first = await rig.enqueue(Signal.ramp(0..<30_000))
        let second = await rig.enqueue(Signal.ramp(30_000..<50_000), startSample: 30_000)
        try await rig.renderer.play()
        let output = await rig.render(52_000)

        // Every rendered frame is the source sample of the same index: offset 0, nothing
        // lost or doubled at the join, and silence right after the last sample.
        #expect(Array(output[Self.startUpFrames..<50_000]) == Signal.ramp(Self.startUpFrames..<50_000))
        #expect(output[50_000...].allSatisfy { $0 == 0 })
        #expect(await rig.sawEvents([.started(first), .finished(first), .started(second), .finished(second)]))
    }

    @Test func theFirstFramesAfterStartUpAreInPlaceAndOnlySoftened() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.constant(0.5, count: 4_800))
        try await rig.renderer.play()
        let output = await rig.render(4_800)
        // The unit's own fade-in: from 2/3 of the level to all of it, never above.
        #expect(abs(output[0] - 0.5 * 2 / 3) < 0.001)
        #expect(zip(output, output.dropFirst()).prefix(Self.startUpFrames).allSatisfy { $0 <= $1 + 1e-6 })
        #expect(output[Self.startUpFrames...].allSatisfy { $0 == 0.5 })
    }

    @Test func aSineContinuesThroughAJoinWithoutAClick() async throws {
        let rig = await OfflineRig()
        let sine = Signal.sine(count: 36_000)
        await rig.enqueue(Array(sine[..<17_003]))
        await rig.enqueue(Array(sine[17_003...]), startSample: 17_003)
        try await rig.renderer.play()
        let output = await rig.render(36_000)
        #expect(Array(output[Self.startUpFrames...]) == Array(sine[Self.startUpFrames...]))
        // No step at the join larger than the sine's own largest step.
        let largestStep = zip(sine, sine.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        let stepsAtJoin = (16_990..<17_020).map { abs(output[$0 + 1] - output[$0]) }
        #expect(stepsAtJoin.allSatisfy { $0 <= largestStep })
    }

    @Test func pauseAndResumeLoseAndRepeatNoSample() async throws {
        let rig = await OfflineRig()
        let item = await rig.enqueue(Signal.ramp(0..<40_000))
        try await rig.renderer.play()
        var output = await rig.render(10_000)
        // Read through the contract, as the play handler does.
        let contract: any AudioRenderer = rig.renderer
        #expect(await contract.isEngineRunning)

        await rig.renderer.pause()
        // The engine is kept and not rendering; the position is where play continues.
        #expect(await !contract.isEngineRunning)
        #expect(await rig.render(2_400).isEmpty)
        let paused = try #require(await rig.renderer.position())
        #expect(paused.item == item)
        #expect(abs(paused.sample - 10_000) <= 512)
        await rig.renderer.pause()

        try await rig.renderer.play()
        output += await rig.render(7_001)
        await rig.renderer.pause()
        try await rig.renderer.play()
        output += await rig.render(25_000)

        #expect(Array(output[Self.startUpFrames..<40_000]) == Signal.ramp(Self.startUpFrames..<40_000))
        #expect(output[40_000...].allSatisfy { $0 == 0 })
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
    }

    @Test func pauseAfterASeekLosesAndRepeatsNoSample() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.constant(0.25, count: 48_000))
        try await rig.renderer.play()
        _ = await rig.render(9_000)
        // A seek flushes the time-pitch unit; what it then holds of the new item must be
        // counted just the same when the player node is stopped for a pause.
        await rig.renderer.stop()
        let item = await rig.enqueue(Signal.ramp(100_000..<130_000), startSample: 100_000)
        var output = await rig.render(7_000)
        await rig.renderer.pause()
        try await rig.renderer.play()
        // And once more: by now the unit has rendered since it was flushed.
        output += await rig.render(3_001)
        await rig.renderer.pause()
        try await rig.renderer.play()
        output += await rig.render(22_000)
        #expect(Array(output[Self.startUpFrames..<30_000]) == Signal.ramp(100_000 + Self.startUpFrames..<130_000))
        #expect(output[30_000...].allSatisfy { $0 == 0 })
        #expect(await eventually { rig.events.values.suffix(2) == [.started(item), .finished(item)] })
    }

    /// A buffer appended to a player that plays its last buffer reaches the render only
    /// after some wall-clock time. A player started on one buffer is in that state at once,
    /// so in a loaded test process the first top-up after a pause came too late: 400
    /// frames of silence, then the rest of the item 400 frames late (15 of 600 runs of
    /// three pauses, 600 renderers in parallel). Every start of the player node, whatever
    /// caused it, hands it two buffers or more.
    @Test func everyStartOfThePlayerNodeHandsItAtLeastTwoBuffers() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        source.feed(Signal.ramp(0..<30_000))
        let item = await rig.enqueue(source)
        #expect(await rig.waitForDelivery(of: item, samples: 30_000))
        try await rig.renderer.play()
        var output = await rig.render(4_000, settling: false)
        var starts = [await rig.renderer.snapshot()]
        // A pause, then the source runs dry.
        await rig.renderer.pause()
        try await rig.renderer.play()
        output += await rig.render(26_000 + 2 * RendererUnderrunTests.grace, settling: false)
        starts.append(await rig.renderer.snapshot())
        #expect(await rig.sawEvents([.started(item), .stalled(item)]))
        // Audio after the underrun.
        source.feed(Signal.ramp(30_000..<40_000))
        #expect(await rig.waitForDelivery(of: item, samples: 40_000))
        output += await rig.render(8_000, settling: false)
        starts.append(await rig.renderer.snapshot())
        // A seek.
        await rig.renderer.stop()
        let next = await rig.enqueue(Signal.ramp(60_000..<70_000), startSample: 60_000)
        await rig.settle()
        _ = await rig.render(2_400)
        starts.append(await rig.renderer.snapshot())

        // Each step started the player node again (a seek twice: at once with nothing,
        // to keep the clock running, and again when the new item's audio came).
        #expect(starts.map(\.playerStartCount) == [1, 2, 3, 5])
        #expect(starts.allSatisfy { $0.buffersAtLastStart >= 2 }, "\(starts.map(\.buffersAtLastStart))")
        // The two buffers join as one: every sample once and in order around each start.
        #expect(Array(output[Self.startUpFrames..<30_000]) == Signal.ramp(Self.startUpFrames..<30_000))
        let afterUnderrun = Run.runs(in: Array(output[30_000...]))
        #expect(afterUnderrun.count == 2, "\(afterUnderrun)")
        if case .ramp(let first, let count) = afterUnderrun.last {
            #expect(first == 30_000 && count > 5_000, "\(afterUnderrun)")
        } else {
            Issue.record("no audio after the underrun: \(afterUnderrun)")
        }
        #expect(await rig.sawEvents([.started(item), .stalled(item), .recovered(item), .started(next)]))
    }

    @Test func aSeekOnAGraphThatHasNotRenderedYetIsExactToo() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.constant(0.25, count: 48_000))
        // Stop before the first play: the unit is flushed before it ever ran.
        await rig.renderer.stop()
        let item = await rig.enqueue(Signal.ramp(0..<30_000))
        try await rig.renderer.play()
        var output = await rig.render(7_000)
        let position = try #require(await rig.renderer.position())
        #expect(position.item == item && abs(position.sample - 7_000) <= 512)
        await rig.renderer.pause()
        try await rig.renderer.play()
        output += await rig.render(25_000)
        #expect(Array(output[Self.startUpFrames..<30_000]) == Signal.ramp(Self.startUpFrames..<30_000))
    }

    @Test func nothingIsRenderedBeforePlay() async throws {
        let rig = await OfflineRig()
        try await rig.renderer.prepare()
        try await rig.renderer.prepare()
        let item = await rig.enqueue(Signal.ramp(0..<4_800))
        await rig.settle()
        #expect(await rig.render(2_400).isEmpty)
        #expect(await !rig.renderer.isEngineRunning)
        #expect(await rig.renderer.position() == RenderPosition(item: item, sample: 0))
        #expect(rig.events.values.isEmpty)
    }

    /// Frames in which a rendered sine is still sounding.
    static func soundingFrames(_ output: [Float]) -> Int {
        (output.lastIndex { abs($0) > 0.05 } ?? -1) + 1
    }

    // Up to 2x, the end of `PlaybackRate.range` (it was 3x).
    @Test(arguments: [(0.5, 96_000), (1.0, 48_000), (2.0, 24_000)])
    func speedScalesTheRenderedDuration(rate: Double, expectedFrames: Int) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        let item = await rig.enqueue(Signal.sine(count: 48_000))
        try await rig.renderer.play()
        let output = await rig.render(expectedFrames + 6_000)
        // Two seconds of audio last 2 / rate seconds, within 3 %.
        #expect(abs(Self.soundingFrames(output) - expectedFrames) <= expectedFrames * 3 / 100)
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
    }

    @Test func aSpeedChangeActsAtOnceOnWhatIsAlreadyScheduled() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.sine(count: 72_000))
        try await rig.renderer.play()
        var output = await rig.render(24_000)
        // One second played at 1x; the two seconds left take one second at 2x. The second
        // that is already on the player node is not re-scheduled: it just plays faster.
        await rig.renderer.setRate(2)
        output += await rig.render(36_000)
        #expect(abs(Self.soundingFrames(output) - 48_000) <= 1_440)
    }

    @Test func speedIsClampedToItsRange() async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(9)
        #expect(await rig.renderer.snapshot().rate == PlaybackRate.range.upperBound)
        await rig.renderer.setRate(0.1)
        #expect(await rig.renderer.snapshot().rate == PlaybackRate.range.lowerBound)
        await rig.renderer.setRate(.nan)
        #expect(await rig.renderer.snapshot().rate == PlaybackRate.normal)
    }
}
