import Foundation
import ListeningContracts
import Testing
@testable import Playback

/// The renderer's bookkeeping types on their own.
@Suite struct RendererPartsTests {
    // MARK: OutputWatch

    @Test func theOutputWatchCountsTheTimeTheClockStandsStillWhilePlaying() {
        var watch = OutputWatch(limit: 2)
        // Not started: nothing is watched.
        #expect(!watch.isWatching)
        #expect(watch.look(rendered: 0, at: 100) == .still)

        watch.start(rendered: 480, at: 10)
        #expect(watch.isWatching)
        #expect(watch.look(rendered: 480, at: 11.9) == .still)
        // The clock moved: the limit runs from here.
        #expect(watch.look(rendered: 960, at: 11.95) == .moving)
        #expect(watch.look(rendered: 960, at: 13.9) == .still)
        #expect(watch.look(rendered: 960, at: 13.95) == .lost)
        #expect(watch.look(rendered: 960, at: 15) == .lost)

        // Stopped (paused): nothing is watched; a start sets the limit going again.
        watch.stop()
        #expect(!watch.isWatching)
        #expect(watch.look(rendered: 960, at: 100) == .still)
        watch.start(rendered: 960, at: 100)
        #expect(watch.look(rendered: 960, at: 101.9) == .still)
        #expect(watch.look(rendered: 960, at: 102) == .lost)
    }

    // MARK: RenderClock

    @Test func theRenderedPositionFollowsThePlayerAndNeverGoesBack() {
        var clock = RenderClock()
        clock.read(playerSampleTime: nil)
        #expect(clock.rendered == 0)
        clock.read(playerSampleTime: 2_304)
        #expect(clock.rendered == 2_304)
        // An older reading moves nothing.
        clock.read(playerSampleTime: 2_000)
        #expect(clock.rendered == 2_304)
    }

    @Test func aRestartedPlayerContinuesTheTimelineFromItsTimeZero() {
        var clock = RenderClock()
        clock.read(playerSampleTime: 12_000)
        // The player's time 0 is the first sample scheduled on the stopped player.
        clock.playerRestarted()
        clock.read(playerSampleTime: 0)
        #expect(clock.rendered == 12_000)
        clock.read(playerSampleTime: 512)
        #expect(clock.rendered == 12_512)

        // Hardware: the start lies a quantum ahead, and until then nothing is delivered.
        clock.playerRestarted()
        clock.read(playerSampleTime: -512)
        clock.read(playerSampleTime: -256)
        #expect(clock.rendered == 12_512)
        clock.read(playerSampleTime: 1_000)
        #expect(clock.rendered == 13_512)
    }

    // MARK: RenderTimeline

    @Test func theTimelineMapsPositionsToItemSamples() {
        var timeline = RenderTimeline()
        #expect(timeline.entry(at: 0) == nil && timeline.scheduledEnd == 0)
        timeline.append(item: 1, itemStart: 5_000, count: 1_000, at: 100)
        timeline.append(item: 1, itemStart: 6_000, count: 500, at: 1_100)
        timeline.append(item: 2, itemStart: 0, count: 800, at: 2_000)
        #expect(timeline.scheduledEnd == 2_800)

        // Before the first sample: where it will begin. Inside: the sample. In the gap
        // before the second item: that item's first sample.
        #expect(timeline.entry(at: 0).map { [$0.item, UInt64($0.sample)] } == [1, 5_000])
        #expect(timeline.entry(at: 1_350).map { [$0.item, UInt64($0.sample)] } == [1, 6_250])
        #expect(timeline.entry(at: 1_800).map { [$0.item, UInt64($0.sample)] } == [2, 0])
        #expect(timeline.entry(at: 2_800) == nil)
        #expect(timeline.itemSample(of: 1, at: 1_350) == 6_250)
        #expect(timeline.itemSample(of: 1, at: 9_000) == 6_500)
        #expect(timeline.itemSample(of: 2, at: 1_350) == nil)

        timeline.removeRendered(before: 1_100)
        #expect(timeline.segments.first?.start == 1_100)
    }

    @Test func theTimelineKnowsWhatAPlayerNodeStillHoldsOfAnItem() {
        var timeline = RenderTimeline()
        timeline.append(item: 1, itemStart: 5_000, count: 1_000, at: 100)
        timeline.append(item: 2, itemStart: 0, count: 800, at: 1_100)
        // The player has delivered up to 600: item 1 has samples 5,500..<6,000 on it.
        #expect(timeline.holds(item: 1, fromItemSample: 5_900, after: 600))
        #expect(timeline.holds(item: 1, fromItemSample: 0, after: 600))
        #expect(!timeline.holds(item: 1, fromItemSample: 6_000, after: 600))
        // Delivered to its end: nothing of it can be taken back.
        #expect(!timeline.holds(item: 1, fromItemSample: 0, after: 1_100))
        #expect(timeline.holds(item: 2, fromItemSample: 0, after: 1_100))
        // An item that is not on the player node at all.
        #expect(!timeline.holds(item: 3, fromItemSample: 0, after: 0))
    }

    @Test func cuttingTheTimelineSaysWhereEachItemContinues() {
        var timeline = RenderTimeline()
        timeline.append(item: 1, itemStart: 5_000, count: 1_000, at: 100)
        timeline.append(item: 1, itemStart: 6_000, count: 500, at: 1_100)
        timeline.append(item: 2, itemStart: 0, count: 800, at: 1_600)
        // The player node was stopped having delivered up to 700.
        let resume = timeline.cut(at: 700)
        #expect(resume == [1: 5_600, 2: 0])
        #expect(timeline.scheduledEnd == 700)
        #expect(timeline.segments == [.init(item: 1, start: 100, itemStart: 5_000, count: 600)])
        // Everything was delivered already: nothing to take back.
        #expect(timeline.cut(at: 900).isEmpty)
        #expect(timeline.scheduledEnd == 700)
    }

    // MARK: HeldAudio

    @Test func heldAudioReleasesTruncatesAndCopiesAcrossChunks() {
        var audio = HeldAudio()
        #expect(audio.end == nil && audio.sampleCount == 0)
        audio.append(PCMChunk(startSample: 100, samples: [1, 2, 3, 4]))
        audio.append(PCMChunk(startSample: 104, samples: [5, 6, 7, 8]))
        #expect(audio.end == 108 && audio.sampleCount == 8)

        var copy = [Float](repeating: 0, count: 5)
        copy.withUnsafeMutableBufferPointer { audio.copy(from: 102, count: 5, to: $0.baseAddress!) }
        #expect(copy == [3, 4, 5, 6, 7])

        // Only whole chunks behind the position go.
        audio.release(before: 103)
        #expect(audio.sampleCount == 8)
        audio.release(before: 104)
        #expect(audio.sampleCount == 4)
        audio.truncate(at: 106)
        #expect(audio.end == 106 && audio.sampleCount == 2)
        audio.truncate(at: 200)
        #expect(audio.end == 106)
    }

    // MARK: OutputGainRamp

    @Test func theGainRampMovesWithRenderedSeconds() {
        var ramp = OutputGainRamp()
        #expect(ramp.current == 1)
        ramp.set(0, over: 2)
        #expect(ramp.current == 1)
        ramp.advance(by: 0.5)
        #expect(abs(ramp.current - 0.75) < 1e-6)
        // A new target starts from where the level is, not from the old target.
        ramp.set(1, over: 1)
        ramp.advance(by: 0.5)
        #expect(abs(ramp.current - 0.875) < 1e-6)
        ramp.advance(by: 10)
        #expect(ramp.current == 1)
        ramp.set(0.5, over: 4)
        ramp.finish()
        #expect(ramp.current == 0.5)
    }

    // MARK: PullGate

    @Test func aPullGateHandsOutEachPermitOnceAndEndsItsWaiter() async {
        let gate = PullGate()
        gate.grant()
        #expect(await gate.wait())
        let waiter = Task { await gate.wait() }
        try? await Task.sleep(for: .milliseconds(20))
        gate.grant()
        #expect(await waiter.value)
        let last = Task { await gate.wait() }
        try? await Task.sleep(for: .milliseconds(20))
        gate.end()
        #expect(await !last.value)
        gate.grant()
        #expect(await !gate.wait())
    }
}
