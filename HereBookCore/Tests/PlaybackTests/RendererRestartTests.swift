import Foundation
import ListeningContracts
import Playback
import Testing

/// The clock after the player node was restarted (a seek, a pause, a truncation inside
/// the horizon, audio after an underrun), each after seconds of playing. Offline engine.
///
/// These began as a review's probes when the graph had a time-pitch unit (until
/// 2026-12-01): the player node's clock counted what the unit pulled, and drifted from the
/// output's at speeds other than 1x. The renderer now plays at 1x only; they stay for the
/// clock across restarts late in a long render.
@Suite struct RendererRestartTests {
    static let sampleRate = CanonicalAudio.sampleRate
    static let tolerance = CanonicalAudio.sampleCount(forSeconds: RendererLimits.positionToleranceSeconds)

    /// Frames rendered after an item's last sample before `finished` may be expected.
    static let tailFrames = sampleRate / 2

    /// A seek (stop, enqueue) after four seconds of playing: the new item starts at once and
    /// plays through, every sample once, and finishes.
    @Test func aSeekPlaysTheNewItemThrough() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.sine(count: 20 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(4 * Self.sampleRate + 137)

        await rig.renderer.stop()
        let total = 10 * Self.sampleRate
        let item = await rig.enqueue(Signal.ramp(50_000..<50_000 + total), startSample: 50_000)
        await rig.settle()
        let output = await rig.render(total + Self.tailFrames)
        #expect(Run.runs(in: output) == [.ramp(first: 50_000, count: total), .silence(Self.tailFrames)])
        #expect(await eventually { rig.events.values.suffix(2) == [.started(item), .finished(item)] })
    }

    /// Pauses after a seek: the player is started as after any other pause.
    @Test func pausesAfterASeekPlayOn() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.sine(count: 20 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(4 * Self.sampleRate)
        await rig.renderer.stop()
        let total = 12 * Self.sampleRate
        let item = await rig.enqueue(Signal.ramp(50_000..<50_000 + total), startSample: 50_000)
        await rig.settle()
        var output = await rig.render(2 * Self.sampleRate + 211)
        for frames in [Self.sampleRate, 1_777] {
            let paused = try #require(await rig.renderer.position())
            await rig.renderer.pause()
            try await rig.renderer.play()
            output += await rig.render(frames)
            let moved = try #require(await rig.renderer.position()).sample - paused.sample
            #expect(abs(moved - frames) <= Self.tolerance, "moved \(moved) samples in \(frames) frames")
        }
        output += await rig.render(total + Self.tailFrames - output.count)
        #expect(Run.runs(in: output) == [.ramp(first: 50_000, count: total), .silence(Self.tailFrames)])
        #expect(await eventually { rig.events.values.suffix(2) == [.started(item), .finished(item)] })
    }

    /// `position()` and `started` after a seek.
    @Test func positionIsRightAfterASeek() async throws {
        let rig = await OfflineRig()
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
            worst = max(worst, abs(position.sample - 50_000 - rendered))
            if rendered == 1_500 {
                #expect(await eventually { rig.events.values.contains(.started(item)) }, "no `started` after 1,500 frames of the item")
            }
        }
        #expect(worst <= Self.tolerance, "worst error \(worst) samples")
    }

    /// The same when the seek is made while paused: the player is started on the paused
    /// engine by `play`.
    @Test func aSeekWhilePausedPlaysTheNewItemFromItsStart() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.sine(count: 20 * Self.sampleRate))
        try await rig.renderer.play()
        _ = await rig.render(4 * Self.sampleRate)
        await rig.renderer.pause()
        await rig.renderer.stop()
        let total = 4 * Self.sampleRate
        let item = await rig.enqueue(Signal.ramp(50_000..<50_000 + total), startSample: 50_000)
        await rig.settle()
        #expect(await rig.renderer.position() == RenderPosition(item: item, sample: 50_000))
        try await rig.renderer.play()

        var output = await rig.render(6_000)
        let position = try #require(await rig.renderer.position())
        #expect(abs(position.sample - 56_000) <= Self.tolerance, "position \(position.sample)")
        output += await rig.render(total + Self.tailFrames - 6_000)
        #expect(Run.runs(in: output) == [.ramp(first: 50_000, count: total), .silence(Self.tailFrames)])
        #expect(await eventually { rig.events.values.suffix(2) == [.started(item), .finished(item)] })
    }

    /// Pause and resume after four seconds of playing: playing continues where it was, at
    /// the pace of the audio, and the item finishes when its audio is over.
    @Test func pauseAndResumePlayOn() async throws {
        let rig = await OfflineRig()
        let total = 20 * Self.sampleRate
        let item = await rig.enqueue(Signal.ramp(0..<total))
        try await rig.renderer.play()
        var output = await rig.render(4 * Self.sampleRate)
        let paused = try #require(await rig.renderer.position())
        await rig.renderer.pause()
        #expect(await rig.renderer.position() == paused)
        try await rig.renderer.play()

        output += await rig.render(Self.sampleRate / 2)
        let later = try #require(await rig.renderer.position())
        let moved = later.sample - paused.sample
        #expect(abs(moved - Self.sampleRate / 2) <= Self.tolerance, "moved \(moved) samples in 0.5 s")
        // Twice more, at render positions of no particular alignment.
        output += await rig.render(3_001)
        await rig.renderer.pause()
        try await rig.renderer.play()
        output += await rig.render(777)
        await rig.renderer.pause()
        try await rig.renderer.play()

        output += await rig.render(total + Self.tailFrames - output.count)
        #expect(Run.runs(in: output) == [.ramp(first: 0, count: total), .silence(Self.tailFrames)])
        #expect(await rig.sawEvents([.started(item), .finished(item)]), "\(rig.events.values)")
    }

    /// A truncation inside the scheduled second restarts the player node too.
    @Test func aTruncationInsideTheHorizonHandsOverToTheNextItem() async throws {
        let rig = await OfflineRig()
        let long = await rig.enqueue(Signal.ramp(0..<30 * Self.sampleRate))
        let next = await rig.enqueue(Signal.ramp(800_000..<800_000 + 2 * Self.sampleRate), startSample: 800_000)
        try await rig.renderer.play()
        var output = await rig.render(4 * Self.sampleRate)
        let position = try #require(await rig.renderer.position())
        // A third of a second ahead: on the player node, not yet delivered.
        let cut = position.sample + 8_000
        let startsBefore = await rig.renderer.snapshot().playerStartCount
        await rig.renderer.truncate(long, atSample: cut)
        #expect(await rig.renderer.snapshot().playerStartCount == startsBefore + 1)

        output += await rig.render(8_000 + 2 * Self.sampleRate + Self.tailFrames)
        // The long item up to the cut, then the next one, then nothing.
        #expect(Run.runs(in: output) == [
            .ramp(first: 0, count: cut), .ramp(first: 800_000, count: 2 * Self.sampleRate), .silence(Self.tailFrames),
        ])
        #expect(await rig.sawEvents([.started(long), .finished(long), .started(next), .finished(next)]))
    }

    /// Audio after an underrun restarts the player node.
    @Test func anUnderrunRecoversAndPlaysTheRest() async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        let firstPart = 4 * Self.sampleRate
        source.feed(Signal.ramp(0..<firstPart))
        #expect(await rig.waitForDelivery(of: item, samples: firstPart))
        try await rig.renderer.play()
        // Four seconds of audio, then a second of nothing.
        let before = await rig.render(5 * Self.sampleRate, settling: false)
        #expect(Run.runs(in: before) == [.ramp(first: 0, count: firstPart), .silence(Self.sampleRate)])
        #expect(await rig.sawEvents([.started(item), .stalled(item)]))

        let secondPart = 2 * Self.sampleRate
        source.feed(Signal.ramp(firstPart..<firstPart + secondPart))
        source.finish()
        #expect(await rig.waitForDelivery(of: item, samples: firstPart + secondPart))
        let output = await rig.render(secondPart + Self.tailFrames)
        // The rest at once, every sample once.
        #expect(Run.runs(in: output) == [.ramp(first: firstPart, count: secondPart), .silence(Self.tailFrames)])
        #expect(await rig.sawEvents([.started(item), .stalled(item), .recovered(item), .finished(item)]))
    }
}
