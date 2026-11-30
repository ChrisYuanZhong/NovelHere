import Foundation
import ListeningContracts
import Playback
import Testing

/// The clock after the player node was restarted (a seek, a pause, a truncation inside
/// the horizon, audio after an underrun) at speeds other than 1x, each after seconds of
/// playing. Offline engine.
///
/// These were a review's probes. The player node's clock counts what the time-pitch unit
/// pulled, the offline engine starts a player on the count of frames it put out, and the
/// two drift apart by (rate - 1) x every frame rendered: the renderer's clock stood still
/// after a restart above 1x, and below 1x the player itself stayed silent until its clock
/// had caught up. At 1x the two clocks are the same, so every test at 1x passed.
///
/// The speeds stop at 2x, the end of `PlaybackRate.range` that `setRate` clamps to (it was 3x).
@Suite struct RendererRestartAtSpeedTests {
    static let sampleRate = CanonicalAudio.sampleRate
    static let tolerance = CanonicalAudio.sampleCount(forSeconds: RendererLimits.positionToleranceSeconds)

    /// Frames rendered after an item's last sample before `finished` may be expected:
    /// what the time-pitch unit takes to let go of the item's end, and a margin.
    static let tailFrames = sampleRate / 2
    /// Frames a restarted player's audio may take to come out: the unit's look-ahead,
    /// 1,024 / rate + 768 frames, which is 2,816 at 0.5x.
    static let leadFrames = 3_000

    /// The first frame of `output` that is audibly not silence.
    static func firstSounding(_ output: [Float]) -> Int {
        output.firstIndex { abs($0) > 0.05 } ?? output.count
    }

    /// The longest silent run in `output[from..<to]`; the whole range when it is not
    /// inside the output (a render that stopped short must fail the test, not trap).
    static func longestSilence(in output: [Float], from: Int, to: Int) -> Int {
        guard from >= 0, from <= to, to <= output.count else { return max(to - from, output.count) }
        return Signal.longestSilence(in: output[from..<to])
    }

    /// A seek (stop, enqueue) after four seconds of playing at speed: the new item starts
    /// at once, plays through without a hole, and finishes.
    @Test(arguments: [0.5, 0.75, 1.5, 2.0])
    func aSeekAtSpeedPlaysTheNewItemThrough(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        await rig.enqueue(Signal.sine(count: 20 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(4 * Self.sampleRate + 137)

        await rig.renderer.stop()
        let item = await rig.enqueue(Signal.sine(count: 10 * Self.sampleRate), startSample: 50_000)
        await rig.settle()
        let expectedFrames = Int(Double(10 * Self.sampleRate) / rate)
        let output = await rig.render(expectedFrames + Self.tailFrames)
        // The flushed unit lets the new item out within a few hundred frames.
        let first = Self.firstSounding(output)
        #expect(first < 1_200, "the item starts after \(first) frames at \(rate)x")
        let silence = Self.longestSilence(in: output, from: first, to: expectedFrames - 2_400)
        #expect(silence < 240, "\(silence) silent frames in the middle of the item at \(rate)x")
        #expect(abs(RendererJoinTests.soundingFrames(output) - expectedFrames) <= expectedFrames * 3 / 100)
        #expect(await eventually { rig.events.values.suffix(2) == [.started(item), .finished(item)] })
    }

    /// Pauses after a seek: the flushed time-pitch unit has rendered again by then, and
    /// the player is started as after any other pause.
    @Test(arguments: [0.5, 2.0])
    func pausesAfterASeekAtSpeedPlayOn(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        await rig.enqueue(Signal.sine(count: 20 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(4 * Self.sampleRate)
        await rig.renderer.stop()
        let total = 12 * Self.sampleRate
        let item = await rig.enqueue(Signal.sine(count: total), startSample: 50_000)
        await rig.settle()
        var output = await rig.render(2 * Self.sampleRate + 211)
        for frames in [Self.sampleRate, 1_777] {
            let paused = try #require(await rig.renderer.position())
            await rig.renderer.pause()
            try await rig.renderer.play()
            output += await rig.render(frames)
            let moved = try #require(await rig.renderer.position()).sample - paused.sample
            #expect(abs(moved - Int(rate * Double(frames))) <= Self.tolerance, "moved \(moved) samples in \(frames) frames at \(rate)x")
        }
        let expectedFrames = Int(Double(total) / rate)
        output += await rig.render(expectedFrames + Self.tailFrames - output.count)
        let silence = Self.longestSilence(in: output, from: Self.firstSounding(output), to: expectedFrames - 2_400)
        #expect(silence < 240, "\(silence) silent frames in the middle of the item at \(rate)x")
        #expect(await eventually { rig.events.values.suffix(2) == [.started(item), .finished(item)] })
    }

    /// `position()` and `started` after a seek at speed.
    @Test(arguments: [0.5, 1.5, 2.0])
    func positionIsRightAfterASeekAtSpeed(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        await rig.enqueue(Signal.sine(count: 20 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(3 * Self.sampleRate + 5_003)
        await rig.renderer.stop()
        let item = await rig.enqueue(Signal.sine(count: 120_000), startSample: 50_000)
        await rig.settle()
        var rendered = 0
        var worst = 0
        for _ in 0..<10 {
            rendered += await rig.render(1_500).count
            let position = try #require(await rig.renderer.position())
            #expect(position.item == item)
            worst = max(worst, abs(position.sample - 50_000 - Int(Double(rendered) * rate)))
            if rendered == 1_500 {
                #expect(await eventually { rig.events.values.contains(.started(item)) }, "no `started` after 1,500 frames of the item")
            }
        }
        #expect(worst <= Self.tolerance, "worst error \(worst) samples at \(rate)x")
    }

    /// The same when the seek is made while paused: the time-pitch unit is flushed on a
    /// paused engine, and the player is started on it by `play`.
    @Test(arguments: [0.5, 2.0])
    func aSeekWhilePausedAtSpeedPlaysTheNewItemFromItsStart(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        await rig.enqueue(Signal.sine(count: 20 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(4 * Self.sampleRate)
        await rig.renderer.pause()
        await rig.renderer.stop()
        let item = await rig.enqueue(Signal.sine(count: 4 * Self.sampleRate), startSample: 50_000)
        await rig.settle()
        #expect(await rig.renderer.position() == RenderPosition(item: item, sample: 50_000))
        try await rig.renderer.play()

        let expectedFrames = Int(Double(4 * Self.sampleRate) / rate)
        var output = await rig.render(6_000)
        let position = try #require(await rig.renderer.position())
        #expect(abs(position.sample - 50_000 - Int(6_000 * rate)) <= Self.tolerance, "position \(position.sample) at \(rate)x")
        output += await rig.render(expectedFrames + Self.tailFrames - 6_000)
        #expect(Self.longestSilence(in: output, from: Self.firstSounding(output), to: expectedFrames - 2_400) < 240)
        #expect(await eventually { rig.events.values.suffix(2) == [.started(item), .finished(item)] })
    }

    /// Pause and resume after four seconds of playing at speed: playing continues where it
    /// was, at the right pace, and the item finishes when its audio is over.
    @Test(arguments: [0.5, 0.75, 1.0, 1.5, 2.0])
    func pauseAndResumeAtSpeedPlaysOn(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        let total = 20 * Self.sampleRate
        let item = await rig.enqueue(Signal.sine(count: total))
        try await rig.renderer.play()
        var output = await rig.render(4 * Self.sampleRate)
        let paused = try #require(await rig.renderer.position())
        await rig.renderer.pause()
        #expect(await rig.renderer.position() == paused)
        try await rig.renderer.play()

        output += await rig.render(Self.sampleRate / 2)
        let later = try #require(await rig.renderer.position())
        // Half a second of output later the position is `rate` half-seconds further.
        let moved = later.sample - paused.sample
        #expect(abs(moved - Int(rate * Double(Self.sampleRate / 2))) <= Self.tolerance, "moved \(moved) samples in 0.5 s at \(rate)x")
        // Twice more, at render positions of no particular alignment.
        output += await rig.render(3_001)
        await rig.renderer.pause()
        try await rig.renderer.play()
        output += await rig.render(777)
        await rig.renderer.pause()
        try await rig.renderer.play()

        let expectedFrames = Int(Double(total) / rate)
        output += await rig.render(expectedFrames + Self.tailFrames - output.count)
        let silence = Self.longestSilence(in: output, from: 0, to: expectedFrames - 2_400)
        #expect(silence < 240, "\(silence) silent frames in the middle of the item at \(rate)x")
        #expect(abs(RendererJoinTests.soundingFrames(output) - expectedFrames) <= expectedFrames * 3 / 100)
        #expect(await rig.sawEvents([.started(item), .finished(item)]), "\(rig.events.values) at \(rate)x")
    }

    /// A truncation inside the scheduled second restarts the player node too.
    @Test(arguments: [0.5, 1.5, 2.0])
    func aTruncationInsideTheHorizonAtSpeedHandsOverToTheNextItem(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        // Told apart by their level, which the time-pitch unit keeps for a sine.
        let long = await rig.enqueue(Signal.sine(amplitude: 0.5, count: 30 * Self.sampleRate))
        let next = await rig.enqueue(Signal.sine(amplitude: 0.1, count: 2 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(4 * Self.sampleRate)
        let position = try #require(await rig.renderer.position())
        // A third of a second of output ahead: on the player node, not yet delivered.
        let cut = position.sample + Int(8_000 * rate)
        let startsBefore = await rig.renderer.snapshot().playerStartCount
        await rig.renderer.truncate(long, atSample: cut)
        #expect(await rig.renderer.snapshot().playerStartCount == startsBefore + 1)

        let nextFrames = Int(Double(2 * Self.sampleRate) / rate)
        let output = await rig.render(8_000 + nextFrames + Self.tailFrames)
        // The long item up to the cut, then the next one, then nothing.
        let peaks = stride(from: 0, to: output.count - 240, by: 240).map { start in
            output[start..<(start + 240)].reduce(0) { max($0, abs($1)) }
        }
        let longFrames = 240 * peaks.count { $0 > 0.3 }
        let nextSounding = 240 * peaks.count { $0 > 0.03 && $0 < 0.2 }
        #expect(abs(longFrames - 8_000) <= 1_200, "\(longFrames) frames of the long item after the truncation at \(rate)x")
        #expect(abs(nextSounding - nextFrames) <= 1_200 + nextFrames * 3 / 100, "\(nextSounding) frames of the next item at \(rate)x")
        #expect(peaks.prefix { $0 > 0.03 }.count >= (8_000 + nextFrames - 1_200) / 240, "a hole in the output at \(rate)x")
        #expect(await rig.sawEvents([.started(long), .finished(long), .started(next), .finished(next)]))
    }

    /// Audio after an underrun restarts the player node.
    @Test(arguments: [0.5, 1.5, 2.0])
    func anUnderrunAtSpeedRecoversAndPlaysTheRest(rate: Double) async throws {
        let rig = await OfflineRig()
        await rig.renderer.setRate(rate)
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        let firstPart = Int(4 * rate * Double(Self.sampleRate))
        source.feed(Signal.sine(count: firstPart))
        #expect(await rig.waitForDelivery(of: item, samples: firstPart))
        try await rig.renderer.play()
        // Four seconds of output, then a second of nothing.
        _ = await rig.render(5 * Self.sampleRate, settling: false)
        #expect(await rig.sawEvents([.started(item), .stalled(item)]))

        let secondPart = Int(2 * rate * Double(Self.sampleRate))
        source.feed(Signal.sine(count: secondPart, phaseSample: firstPart))
        source.finish()
        #expect(await rig.waitForDelivery(of: item, samples: firstPart + secondPart))
        let output = await rig.render(2 * Self.sampleRate + Self.tailFrames)
        // The silence the unit had pulled during the underrun comes out first.
        let first = Self.firstSounding(output)
        #expect(first < Self.leadFrames, "the audio comes back after \(first) frames at \(rate)x")
        #expect(Self.longestSilence(in: output, from: first, to: first + 2 * Self.sampleRate - 2_400) < 240)
        #expect(abs(RendererJoinTests.soundingFrames(output) - first - 2 * Self.sampleRate) <= 1_440)
        #expect(await rig.sawEvents([.started(item), .stalled(item), .recovered(item), .finished(item)]))
    }

    /// A change of speed in mid-play, then restarts: the clock goes by what the player
    /// delivered, whatever speeds it was pulled at before.
    @Test func speedChangesInMidPlayLeaveTheClockRightAcrossRestarts() async throws {
        let rig = await OfflineRig()
        let total = 40 * Self.sampleRate
        let item = await rig.enqueue(Signal.sine(count: total))
        try await rig.renderer.play()
        _ = await rig.render(2 * Self.sampleRate)
        await rig.renderer.setRate(2)
        _ = await rig.render(2 * Self.sampleRate)
        await rig.renderer.setRate(0.5)
        _ = await rig.render(2 * Self.sampleRate)
        // 2 s at 1x, 2 s at 2x, 2 s at 0.5x: seven seconds of the item.
        var position = try #require(await rig.renderer.position())
        #expect(abs(position.sample - 7 * Self.sampleRate) <= Self.tolerance, "position \(position.sample)")

        await rig.renderer.pause()
        try await rig.renderer.play()
        _ = await rig.render(Self.sampleRate)
        position = try #require(await rig.renderer.position())
        #expect(abs(position.sample - 7 * Self.sampleRate - Self.sampleRate / 2) <= Self.tolerance, "position \(position.sample)")

        await rig.renderer.setRate(2)
        await rig.renderer.pause()
        try await rig.renderer.play()
        let output = await rig.render(Self.sampleRate)
        position = try #require(await rig.renderer.position())
        #expect(abs(position.sample - 7 * Self.sampleRate - Self.sampleRate / 2 - 2 * Self.sampleRate) <= Self.tolerance, "position \(position.sample)")
        #expect(Self.longestSilence(in: output, from: 0, to: Self.sampleRate) < 240)
        #expect(await rig.sawEvents([.started(item)]))
    }
}
