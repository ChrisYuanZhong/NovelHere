import Foundation
import ListeningContracts
import Playback
import Testing

/// The queue: what an item plays (end, gain, fade-in), taking audio back (stop, truncate),
/// and how much is decoded ahead. Offline engine.
@Suite struct RendererQueueTests {
    static let startUpFrames = RendererJoinTests.startUpFrames

    @Test func gainFadeInAndEndSampleShapeAnItemExactly() async throws {
        let rig = await OfflineRig()
        // A lead-in, so the item under test is past the time-pitch unit's own start-up.
        let leadIn = await rig.enqueue(Signal.ramp(0..<2_400))
        let item = await rig.enqueue(
            Signal.ramp(10_000..<20_000), startSample: 10_000, endSample: 16_000, fadeInSamples: 240, gain: 0.5)
        try await rig.renderer.play()
        let output = await rig.render(12_000)

        let source = Signal.ramp(10_000..<16_000)
        let expected = source.indices.map { index in
            source[index] * (0.5 * (index < 240 ? Float(index) / 240 : 1))
        }
        #expect(Array(output[2_400..<8_400]) == expected)
        // The item's first sample is silent, its 240th is at the full gain, and nothing
        // of it is played at or after the end sample.
        #expect(output[2_400] == 0)
        #expect(output[2_640] == Signal.ramp(10_240..<10_241)[0] * 0.5)
        #expect(output[8_400...].allSatisfy { $0 == 0 })
        #expect(await rig.sawEvents([.started(leadIn), .finished(leadIn), .started(item), .finished(item)]))
    }

    @Test func stopFlushesSendsNoEventAndKeepsPlaying() async throws {
        let rig = await OfflineRig()
        let old = await rig.enqueue(Signal.ramp(0..<48_000))
        try await rig.renderer.play()
        _ = await rig.render(12_000)
        #expect(await rig.sawEvents([.started(old)]))

        // A seek: stop, then enqueue from the new place. No play.
        await rig.renderer.stop()
        #expect(await rig.renderer.position() == nil)
        #expect(await rig.renderer.snapshot().isPlaying)
        let silence = await rig.render(4_800)
        #expect(silence.count == 4_800 && silence.allSatisfy { $0 == 0 })

        let new = await rig.enqueue(Signal.ramp(100_000..<112_000), startSample: 100_000)
        let output = await rig.render(16_000)
        // Nothing of the old item comes out any more, not even what the time-pitch unit
        // had pulled: after its look-ahead of silence the new item plays from its first
        // sample.
        let runs = Run.runs(in: output)
        #expect(runs.count == 3)
        guard case .silence(let lead) = runs[0], case .silence = runs[2] else {
            Issue.record("unexpected output: \(runs)")
            return
        }
        #expect(lead < 2_400)
        #expect(runs[1] == .ramp(first: 100_000, count: 12_000))
        // No `finished` for the item that was removed, then or later.
        #expect(await rig.sawEvents([.started(old), .started(new), .finished(new)]))
    }

    @Test func aSeekRightAfterStopEntersTheNewItemAtItsFirstSample() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.constant(0.25, count: 48_000))
        try await rig.renderer.play()
        _ = await rig.render(12_000)
        await rig.renderer.stop()
        await rig.enqueue(Signal.ramp(100_000..<112_000), startSample: 100_000)
        let output = await rig.render(14_000)
        // The flushed unit starts up again: the new item's first frames are softened (its
        // free fade-in), in place, and then exact. Not one frame of the old level is left.
        #expect(abs(output[0] - Signal.ramp(100_000..<100_001)[0] * 2 / 3) < 0.001)
        #expect(Array(output[Self.startUpFrames..<12_000]) == Signal.ramp(100_000 + Self.startUpFrames..<112_000))
        #expect(output[12_000...].allSatisfy { $0 == 0 })
    }

    @Test func truncateBeyondTheScheduledHorizonIsExact() async throws {
        let rig = await OfflineRig()
        let long = await rig.enqueue(Signal.ramp(0..<96_000))
        let next = await rig.enqueue(Signal.ramp(200_000..<206_000), startSample: 200_000)
        try await rig.renderer.play()
        var output = await rig.render(12_000)
        // 2 s ahead of the render position: still PCM the renderer holds.
        await rig.renderer.truncate(long, atSample: 60_000)
        output += await rig.render(60_000)

        #expect(Array(Run.runs(in: Array(output[Self.startUpFrames...])).prefix(2)) == [
            .ramp(first: Self.startUpFrames, count: 60_000 - Self.startUpFrames),
            .ramp(first: 200_000, count: 6_000),
        ])
        #expect(await rig.sawEvents([.started(long), .finished(long), .started(next), .finished(next)]))
    }

    @Test func truncateInsideTheHorizonTakesBackWhatThePlayerHasNotDelivered() async throws {
        let rig = await OfflineRig()
        let long = await rig.enqueue(Signal.ramp(0..<96_000))
        let next = await rig.enqueue(Signal.ramp(200_000..<206_000), startSample: 200_000)
        try await rig.renderer.play()
        var output = await rig.render(12_000)
        // A third of a second ahead: on the player node already, but not delivered.
        await rig.renderer.truncate(long, atSample: 20_000)
        output += await rig.render(20_000)

        #expect(Array(Run.runs(in: Array(output[Self.startUpFrames...])).prefix(2)) == [
            .ramp(first: Self.startUpFrames, count: 20_000 - Self.startUpFrames),
            .ramp(first: 200_000, count: 6_000),
        ])
        #expect(await rig.sawEvents([.started(long), .finished(long), .started(next), .finished(next)]))
    }

    @Test func truncateAtAPointAlreadyPassedEndsTheItemNow() async throws {
        let rig = await OfflineRig()
        let long = await rig.enqueue(Signal.ramp(0..<96_000))
        let next = await rig.enqueue(Signal.ramp(200_000..<206_000), startSample: 200_000)
        try await rig.renderer.play()
        var output = await rig.render(12_000)
        await rig.renderer.truncate(long, atSample: 6_000)
        output += await rig.render(12_000)

        // What the time-pitch unit had pulled is played out (under a tenth of a second),
        // and the next item follows it without a gap.
        let runs = Run.runs(in: Array(output[Self.startUpFrames...]))
        guard case .ramp(first: Self.startUpFrames, count: let played) = runs[0] else {
            Issue.record("unexpected output: \(runs)")
            return
        }
        let end = Self.startUpFrames + played
        #expect(end >= 12_000 && end - 12_000 < 2_400)
        #expect(runs[1] == .ramp(first: 200_000, count: 6_000))
        #expect(await rig.sawEvents([.started(long), .finished(long), .started(next), .finished(next)]))
    }

    /// The lazy cut (design-2 §1.4) as the coordinator makes it: the item playing ends at a
    /// future unit boundary, the item queued behind it is dropped (truncated at its first
    /// sample), and the new audio is queued. Beyond the scheduled horizon (2.5 s ahead) and
    /// inside it (a third of a second ahead, which takes back what the player node holds):
    /// the old audio stops on the sample and the new audio follows with no gap.
    @Test(arguments: [60_000, 20_000])
    func aCutAtAFutureBoundaryLandsOnTheSampleAndTheNewAudioFollowsWithNoGap(cut: Int) async throws {
        let rig = await OfflineRig()
        let playing = await rig.enqueue(Signal.ramp(0..<96_000))
        let bridged = await rig.enqueue(Signal.ramp(100_000..<148_000), startSample: 100_000)
        try await rig.renderer.play()
        var output = await rig.render(12_000)
        await rig.renderer.truncate(playing, atSample: cut)
        await rig.renderer.truncate(bridged, atSample: 0)
        let new = await rig.enqueue(Signal.ramp(300_000..<312_000), startSample: 300_000)
        output += await rig.render(cut + 12_000)

        #expect(Array(Run.runs(in: Array(output[Self.startUpFrames...])).prefix(2)) == [
            .ramp(first: Self.startUpFrames, count: cut - Self.startUpFrames),
            .ramp(first: 300_000, count: 12_000),
        ])
        #expect(await rig.sawEvents([.started(playing), .finished(playing), .finished(bridged), .started(new), .finished(new)]))
    }

    @Test func truncateIgnoresUnknownItemsAndALaterEnd() async throws {
        let rig = await OfflineRig()
        let item = await rig.enqueue(Signal.ramp(0..<24_000), endSample: 12_000)
        await rig.renderer.truncate(RenderItemID(), atSample: 100)
        await rig.renderer.truncate(item, atSample: 18_000)
        try await rig.renderer.play()
        let output = await rig.render(20_000)
        #expect(Run.runs(in: Array(output[Self.startUpFrames...])) == [
            .ramp(first: Self.startUpFrames, count: 12_000 - Self.startUpFrames), .silence(8_000),
        ])
        // Ended: truncating it now changes nothing and sends nothing.
        await rig.renderer.truncate(item, atSample: 0)
        _ = await rig.render(2_400)
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
    }

    @Test func anItemWithNothingToPlayFinishesAloneInItsTurn() async throws {
        let rig = await OfflineRig()
        let first = await rig.enqueue(Signal.ramp(0..<6_000))
        let empty = await rig.enqueue([Float]())
        let endsBeforeItStarts = await rig.enqueue(Signal.ramp(50_000..<56_000), startSample: 50_000, endSample: 50_000)
        let last = await rig.enqueue(Signal.ramp(6_000..<12_000), startSample: 6_000)
        try await rig.renderer.play()
        let output = await rig.render(14_000)
        #expect(Array(output[Self.startUpFrames..<12_000]) == Signal.ramp(Self.startUpFrames..<12_000))
        #expect(await rig.sawEvents([
            .started(first), .finished(first), .finished(empty), .finished(endsBeforeItStarts),
            .started(last), .finished(last),
        ]))
    }

    @Test func aSourceThatThrowsIsPlayedOutThenFailsAndTheQueuePlaysOn() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        source.feed(Signal.ramp(0..<6_000))
        source.fail()
        let failing = await rig.enqueue(source)
        let next = await rig.enqueue(Signal.ramp(6_000..<12_000), startSample: 6_000)
        let failsAtOnce = GrowingSource()
        failsAtOnce.fail()
        let nothingToPlay = await rig.enqueue(failsAtOnce)
        try await rig.renderer.play()
        let output = await rig.render(14_000)
        #expect(Array(output[Self.startUpFrames..<12_000]) == Signal.ramp(Self.startUpFrames..<12_000))
        #expect(await rig.sawEvents([
            .started(failing), .failed(failing), .started(next), .finished(next), .failed(nothingToPlay),
        ]))
    }

    @Test func aSourceThatBreaksTheContractFailsItsItem() async throws {
        struct Gappy: PCMSource {
            func next(maxSamples: Int) async throws -> PCMChunk? {
                // Never contiguous with what it returned before.
                PCMChunk(startSample: 0, samples: Signal.ramp(0..<1_200))
            }
        }
        let rig = await OfflineRig()
        let item = await rig.enqueue(Gappy())
        try await rig.renderer.play()
        let output = await rig.render(6_000)
        #expect(output.count { $0 != 0 } == 1_200)
        #expect(await rig.sawEvents([.started(item), .failed(item)]))
    }

    @Test func onlyTheDecodeWindowIsHeldHoweverLongTheItem() async throws {
        let rig = await OfflineRig()
        let window = CanonicalAudio.sampleCount(forSeconds: RendererLimits.decodeWindowSeconds)
        let chunk = CanonicalAudio.sampleRate / 2
        // Three minutes of audio, and a second item behind it.
        let long = await rig.enqueue(Signal.constant(0.1, count: 180 * CanonicalAudio.sampleRate))
        let behind = await rig.enqueue(Signal.constant(0.1, count: 60 * CanonicalAudio.sampleRate))
        await rig.settle()
        var items = await rig.renderer.snapshot().items
        #expect(items[0].id == long && items[1].id == behind)
        #expect(items[0].deliveredSamples >= window - chunk && items[0].deliveredSamples <= window + chunk)
        // The item behind has its first chunk ready for the join, and no more.
        #expect(items[1].deliveredSamples == chunk)

        // Ten seconds played: ten more seconds pulled, and the played ones let go.
        try await rig.renderer.play()
        _ = await rig.render(10 * CanonicalAudio.sampleRate)
        await rig.settle()
        items = await rig.renderer.snapshot().items
        #expect(abs(items[0].deliveredSamples - (window + 10 * CanonicalAudio.sampleRate)) <= 2 * chunk)
        #expect(items[0].heldSamples <= window + 2 * chunk)
        #expect(items[1].deliveredSamples == chunk)
    }

    // MARK: A long queue (a review's probes)

    /// The decode window was counted over the whole queue while every queued item held a
    /// first chunk whatever the window: with 60 items behind it, an item longer than the
    /// window never got room to pull again. It played 30 s, stalled and never finished.
    @Test func anOpenHeadIsNotStarvedByTheQueueBehindIt() async throws {
        let rig = await OfflineRig()
        let rate = CanonicalAudio.sampleRate
        let head = await rig.enqueue(Signal.constant(0.1, count: 40 * rate))
        await rig.settle()
        for _ in 0..<61 {
            await rig.enqueue(Signal.constant(0.2, count: rate))
        }
        await rig.settle()
        try await rig.renderer.play()
        let output = await rig.render(42 * rate)
        let headFrames = output.count { abs($0 - 0.1) < 0.001 }
        #expect(!rig.events.values.contains(.stalled(head)))
        #expect(rig.events.values.contains(.finished(head)))
        #expect(abs(headFrames - 40 * rate) <= 1_024, "\(headFrames) frames of the head were rendered")
    }

    /// A chapter of short pieces enqueued in one go plays to its end, every item joined to
    /// the next, and no more than the window is ever held.
    @Test func aLongQueueOfShortItemsPlaysToItsEndInsideTheWindow() async throws {
        let rig = await OfflineRig()
        let rate = CanonicalAudio.sampleRate
        let window = CanonicalAudio.sampleCount(forSeconds: RendererLimits.decodeWindowSeconds)
        var items: [RenderItemID] = []
        for index in 0..<70 {
            items.append(await rig.enqueue(Signal.constant(index % 2 == 0 ? 0.1 : 0.2, count: 2 * rate)))
        }
        await rig.settle()
        // Sources are filled in queue order: fifteen items are the window, the next one
        // could not begin, and the one behind that has its first chunk for the join.
        var snapshot = await rig.renderer.snapshot()
        #expect(snapshot.items.reduce(0) { $0 + $1.heldSamples } <= window + rate)
        #expect(snapshot.items.count { $0.deliveredSamples > 0 } <= 17)
        #expect(snapshot.items[69].deliveredSamples == 0)

        try await rig.renderer.play()
        var output: [Float] = []
        while output.count < 142 * rate {
            output += await rig.render(10 * rate)
            snapshot = await rig.renderer.snapshot()
            #expect(snapshot.items.reduce(0) { $0 + $1.heldSamples } <= window + rate)
        }
        let sounding = output.count { $0 > 0.05 }
        var expected: [RendererEvent] = []
        for item in items { expected += [.started(item), .finished(item)] }
        #expect(await rig.sawEvents(expected))
        #expect(sounding == 140 * rate, "\(sounding) frames of audio were rendered")
        #expect(output[RendererJoinTests.startUpFrames..<(140 * rate)].allSatisfy { $0 == 0.1 || $0 == 0.2 })
    }

    /// Sentence-sized items, each over within its first chunk: the same rule.
    @Test func aQueueOfItemsShorterThanAChunkIsFilledInOrder() async throws {
        let rig = await OfflineRig()
        var items: [RenderItemID] = []
        for index in 0..<200 {
            items.append(await rig.enqueue(Signal.ramp(index * 300..<(index + 1) * 300), startSample: index * 300))
        }
        await rig.settle()
        try await rig.renderer.play()
        let output = await rig.render(62_000)
        #expect(Array(output[Self.startUpFrames..<60_000]) == Signal.ramp(Self.startUpFrames..<60_000))
        let last = items[199]
        #expect(await eventually { rig.events.values.count == 400 && rig.events.values.last == .finished(last) })
    }

    // MARK: The player node

    /// Canceling an item that is queued and not on the player node leaves the player
    /// node alone: a restart is 30 to 45 ms of silence on audio hardware, here in the
    /// middle of the item that is playing. A review's finding; the item's cursor, which
    /// stands at its first sample, was taken for something scheduled.
    @Test func truncatingAnItemThatIsNotOnThePlayerNodeDoesNotRestartIt() async throws {
        let rig = await OfflineRig()
        let head = await rig.enqueue(Signal.ramp(0..<96_000))
        let queued = await rig.enqueue(Signal.ramp(100_000..<106_000), startSample: 100_000)
        let last = await rig.enqueue(Signal.ramp(96_000..<98_400), startSample: 96_000)
        try await rig.renderer.play()
        var output = await rig.render(12_000)
        let starts = await rig.renderer.snapshot().playerStartCount
        // The cloud piece arrived: the queued item is not wanted at all.
        await rig.renderer.truncate(queued, atSample: 0)
        #expect(await rig.renderer.snapshot().playerStartCount == starts)
        // Nor for an end beyond the scheduled second of the item that is playing.
        await rig.renderer.truncate(head, atSample: 90_000)
        #expect(await rig.renderer.snapshot().playerStartCount == starts)
        output += await rig.render(84_000)
        #expect(await rig.renderer.snapshot().playerStartCount == starts)
        #expect(Run.runs(in: Array(output[Self.startUpFrames...])).prefix(2) == [
            .ramp(first: Self.startUpFrames, count: 90_000 - Self.startUpFrames), .ramp(first: 96_000, count: 2_400),
        ])
        #expect(await rig.sawEvents([.started(head), .finished(head), .finished(queued), .started(last), .finished(last)]))

        // Inside the scheduled second it has to: that is what takes the audio back.
        let long = await rig.enqueue(Signal.ramp(0..<48_000))
        _ = await rig.render(6_000)
        await rig.renderer.truncate(long, atSample: 12_000)
        #expect(await rig.renderer.snapshot().playerStartCount > starts)
    }

    // 2x is the end of `PlaybackRate.range` (it was 3x).
    @Test(arguments: [1.0, 2.0])
    func thePlayerNodeHoldsNoMoreThanTheHorizon(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        await rig.enqueue(Signal.sine(count: 20 * CanonicalAudio.sampleRate))
        try await rig.renderer.play()
        // One second of output is `rate` seconds of the item.
        let horizon = Int(RendererLimits.scheduledHorizonSeconds * rate * Double(CanonicalAudio.sampleRate))
        for _ in 0..<20 {
            _ = await rig.render(1_500)
            let scheduled = await rig.renderer.snapshot().scheduledSamples
            #expect(scheduled <= horizon && scheduled >= horizon / 2, "\(scheduled) samples scheduled")
        }
    }

    @Test func anEndSetBeforeTheFirstChunkClipsWhatArrives() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        await rig.renderer.truncate(item, atSample: 3_000)
        source.feed(Signal.ramp(0..<6_000))
        // The source is not asked again once the end is reached, although it has not ended.
        #expect(await eventually { await rig.renderer.snapshot().items.first?.sourceIsDone == true })
        #expect(await rig.renderer.snapshot().items.first?.deliveredSamples == 3_000)
        try await rig.renderer.play()
        let output = await rig.render(6_000, settling: false)
        #expect(output.count { $0 != 0 } == 3_000)
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
    }

    @Test func aGainThatIsNotANumberPlaysUnchanged() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.ramp(0..<4_800), gain: .nan)
        try await rig.renderer.play()
        let output = await rig.render(4_800)
        #expect(Array(output[Self.startUpFrames...]) == Signal.ramp(Self.startUpFrames..<4_800))
    }

    @Test func aRendererThatIsLetGoEndsItsPulls() async throws {
        final class Probe: PCMSource {
            let wasAsked = Collected<Bool>()
            let wasCanceled = Collected<Bool>()
            func next(maxSamples: Int) async throws -> PCMChunk? {
                wasAsked.append(true)
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    wasCanceled.append(true)
                    throw error
                }
                return nil
            }
        }
        let probe = Probe()
        do {
            let renderer = EngineAudioRenderer(offlineMaximumFrameCount: 512)
            await renderer.enqueue(RenderItem(source: probe))
            #expect(await eventually { probe.wasAsked.values == [true] })
        }
        #expect(await eventually { probe.wasCanceled.values == [true] })
    }

    @Test func stopCancelsThePullsOfWhatItRemoves() async throws {
        final class Probe: PCMSource {
            let wasAsked = Collected<Bool>()
            let wasCanceled = Collected<Bool>()
            func next(maxSamples: Int) async throws -> PCMChunk? {
                wasAsked.append(true)
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    wasCanceled.append(true)
                    throw error
                }
                return nil
            }
        }
        let rig = await OfflineRig()
        let probe = Probe()
        await rig.enqueue(probe)
        try await rig.renderer.play()
        #expect(await eventually { probe.wasAsked.values == [true] })
        await rig.renderer.stop()
        #expect(await eventually { probe.wasCanceled.values == [true] })
        _ = await rig.render(12_000, settling: false)
        #expect(rig.events.values.isEmpty)
    }
}
