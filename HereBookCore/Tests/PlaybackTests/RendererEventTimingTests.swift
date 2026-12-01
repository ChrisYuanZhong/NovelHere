import Foundation
import ListeningContracts
import Playback
import Testing

/// When `started` and `finished` are sent, against the frames that were rendered by then.
/// Offline engine, with render quanta of several sizes: an event is sent after the quantum
/// that rendered its sample, never before it and never a quantum later.
///
/// A review's probe, when a time-pitch unit sat in the graph (until 2026-12-01): `finished`
/// came up to 185 frames before the item's last sample at 1x.
@Suite struct RendererEventTimingTests {
    /// Renders in quanta of `quantum` frames until `total` frames are out, and tells for
    /// each of `checks` the number of frames rendered when it first held.
    static func render(
        _ rig: OfflineRig, total: Int, quantum: Int, checks: [@Sendable (RendererSnapshot) -> Bool]
    ) async -> (output: [Float], firstTrueAt: [Int?]) {
        var output: [Float] = []
        var firstTrueAt = [Int?](repeating: nil, count: checks.count)
        while output.count < total {
            let step = await rig.renderer.renderOffline(frameCount: quantum)
            if step.isEmpty { break }
            output += step
            let snapshot = await rig.renderer.snapshot()
            for (index, check) in checks.enumerated() where firstTrueAt[index] == nil && check(snapshot) {
                firstTrueAt[index] = output.count
            }
        }
        return (output, firstTrueAt)
    }

    @Test(arguments: [64, 300, 480, 512, 1_000])
    func finishedIsNotSentBeforeTheLastSampleWasRendered(quantum: Int) async throws {
        let rig = await OfflineRig()
        let item = await rig.enqueue(Signal.ramp(0..<12_345))
        await rig.settle()
        try await rig.renderer.play()
        let (output, at) = await Self.render(rig, total: 16_000, quantum: quantum, checks: [{ $0.items.isEmpty }])
        let lastAudible = (output.lastIndex { $0 != 0 } ?? -1) + 1
        let finished = try #require(at[0])
        #expect(lastAudible == 12_345)
        #expect(finished >= lastAudible, "finished \(lastAudible - finished) frames before the last sample")
        // And by the end of the quantum that rendered it.
        #expect(finished - lastAudible < quantum, "finished \(finished - lastAudible) frames after the last sample")
        #expect(await rig.renderer.position() == nil)
        #expect(await rig.sawEvents([.started(item), .finished(item)]))
    }

    /// At a join the first item is finished when its last sample is out, and the second
    /// is started when its first sample is: neither before.
    @Test(arguments: [64, 300, 512])
    func atAJoinNeitherEventComesBeforeItsSample(quantum: Int) async throws {
        let rig = await OfflineRig()
        let first = await rig.enqueue(Signal.ramp(0..<12_345))
        let second = await rig.enqueue(Signal.ramp(20_000..<26_000), startSample: 20_000)
        await rig.settle()
        try await rig.renderer.play()
        let (output, at) = await Self.render(rig, total: 20_000, quantum: quantum, checks: [
            { $0.items.first?.id == first && $0.items[0].hasStarted },
            { $0.items.first?.id != first },
            { $0.items.first?.id == second && $0.items[0].hasStarted },
        ])
        let firstStarted = try #require(at[0])
        let firstFinished = try #require(at[1])
        let secondStarted = try #require(at[2])
        #expect(output[12_344] == Signal.ramp(12_344..<12_345)[0] && output[12_345] == Signal.ramp(20_000..<20_001)[0])
        // The very first frame of a new graph is the item's first sample.
        #expect(firstStarted >= 1 && firstStarted <= quantum)
        #expect(firstFinished >= 12_345 && firstFinished < 12_345 + quantum, "finished at frame \(firstFinished)")
        #expect(secondStarted >= 12_346 && secondStarted < 12_346 + quantum, "started at frame \(secondStarted)")
        #expect(await rig.sawEvents([.started(first), .finished(first), .started(second), .finished(second)]))
    }

    /// After an underrun `started` (before the item's first sample) and `recovered` (in its
    /// middle) are not sent before the audio comes out again, wherever the render quanta
    /// fell.
    @Test(arguments: [64, 300, 512])
    func afterAnUnderrunStartedAndRecoveredWaitForTheAudio(quantum: Int) async throws {
        let rig = await OfflineRig()
        let source = GrowingSource()
        let item = await rig.enqueue(source)
        try await rig.renderer.play()
        var (output, at) = await Self.render(rig, total: 9_000, quantum: quantum, checks: [])
        #expect(await rig.sawEvents([.stalled(item)]))

        source.feed(Signal.ramp(0..<6_000))
        #expect(await rig.waitForDelivery(of: item, samples: 6_000))
        let before = output.count
        (output, at) = await Self.render(rig, total: 15_000, quantum: quantum, checks: [{ $0.items.first?.hasStarted == true }])
        let firstFrame = try #require(output.firstIndex { $0 != 0 }) + before
        let started = try #require(at[0]) + before
        #expect(started > firstFrame, "started \(firstFrame + 1 - started) frames before the first sample")
        #expect(started <= firstFrame + quantum, "started \(started - firstFrame) frames after the first sample")
        #expect(await rig.sawEvents([.stalled(item), .started(item), .stalled(item)]))

        // The same in the middle of the item.
        source.feed(Signal.ramp(6_000..<12_000))
        source.finish()
        #expect(await rig.waitForDelivery(of: item, samples: 12_000))
        var recoveredAt: Int?
        var again: [Float] = []
        while again.count < 9_000 {
            again += await rig.renderer.renderOffline(frameCount: quantum)
            if recoveredAt == nil, rig.events.values.contains(.recovered(item)) { recoveredAt = again.count }
            // The event consumer is another task: give it its turn before the next quantum.
            if recoveredAt == nil { try await Task.sleep(for: .milliseconds(1)) }
        }
        let firstAgain = try #require(again.firstIndex { $0 != 0 })
        let recovered = try #require(recoveredAt)
        #expect(recovered > firstAgain, "recovered \(firstAgain + 1 - recovered) frames before the audio")
        #expect(await rig.sawEvents([.stalled(item), .started(item), .stalled(item), .recovered(item), .finished(item)]))
    }

    /// An item that follows another and has no audio yet: its turn began where the audio
    /// of the item before it ended, not when that item's `finished` was sent.
    @Test func theGraceBeforeAStallCountsFromTheEndOfTheAudioBefore() async throws {
        let rig = await OfflineRig()
        let first = await rig.enqueue(Signal.sine(count: 24_000))
        let second = await rig.enqueue(GrowingSource())
        await rig.settle()
        try await rig.renderer.play()
        let grace = CanonicalAudio.sampleCount(forSeconds: RendererLimits.stallGraceSeconds)
        // The first item's 24,000 frames, then the grace period of silence.
        _ = await rig.render(24_000 + grace - 1_024, settling: false)
        #expect(await rig.sawEvents([.started(first), .finished(first)]))
        _ = await rig.render(2_048, settling: false)
        #expect(await rig.sawEvents([.started(first), .finished(first), .stalled(second)]))
    }

    /// A coordinator that pauses on `finished` (a sleep timer at the end of a chapter)
    /// cuts nothing off: after the next `play` nothing of the item comes out.
    @Test func pausingOnFinishedLeavesNothingOfTheItemForTheNextPlay() async throws {
        let rig = await OfflineRig()
        await rig.enqueue(Signal.sine(count: 24_000))
        await rig.settle()
        try await rig.renderer.play()
        let (_, at) = await Self.render(rig, total: 40_000, quantum: 300, checks: [{ $0.items.isEmpty }])
        #expect(at[0] != nil)
        // `render` stops at nothing: pause at the first pass after the event instead.
        let again = await OfflineRig()
        await again.enqueue(Signal.sine(count: 24_000))
        await again.settle()
        try await again.renderer.play()
        var frames = 0
        while await !again.renderer.snapshot().items.isEmpty, frames < 40_000 {
            frames += await again.renderer.renderOffline(frameCount: 300).count
        }
        await again.renderer.pause()
        try await again.renderer.play()
        let after = await again.render(6_000)
        #expect(after.count == 6_000 && after.allSatisfy { $0 == 0 }, "\(after.count { $0 != 0 }) frames of the item after the pause")
    }
}
