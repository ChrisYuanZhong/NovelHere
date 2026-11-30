import AVFAudio
import Foundation
import ListeningContracts
import Playback
import Testing

/// The same renderer on the audio hardware of this machine, with the output level at 0 so
/// that nothing is heard. It shows what the offline engine cannot: the engine really
/// starts and pauses, the timer drives the queue, and the player node's clock as the
/// system places it (`AudioGraph.startPlayer`) keeps position and events right across a
/// restart at speed.
///
/// Not part of the default run: these tests open the audio hardware and wait on wall-clock
/// time. Run them with `HEREBOOK_AUDIO_HARDWARE_TESTS=1 swift test --filter RendererDeviceTests`
/// after a change to the renderer's clock, scheduling or graph. Skipped on a machine
/// without an audio output. The speeds stop at 2x, the end of `PlaybackRate.range` (it was 3x).
@Suite(.serialized) struct RendererDeviceTests {
    static let isEnabled: Bool = {
        guard ProcessInfo.processInfo.environment["HEREBOOK_AUDIO_HARDWARE_TESTS"] == "1" else { return false }
        // The engine must outlive the question: its output node does not keep it alive.
        let engine = AVAudioEngine()
        return withExtendedLifetime(engine) {
            let format = engine.outputNode.outputFormat(forBus: 0)
            return format.sampleRate > 0 && format.channelCount > 0
        }
    }()

    static let sampleRate = CanonicalAudio.sampleRate

    /// A silent device renderer and what it has sent.
    static func rig(rate: Double = 1) async -> (EngineAudioRenderer, Collected<RendererEvent>, Task<Void, Never>) {
        let renderer = EngineAudioRenderer()
        let events = Collected<RendererEvent>()
        let stream = await renderer.events()
        let consumer = Task {
            for await event in stream { events.append(event) }
        }
        await renderer.setOutputGain(0, rampSeconds: 0)
        await renderer.setRate(rate)
        return (renderer, events, consumer)
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// A seek after seconds of playing at speed: the new item starts at once, its position
    /// moves at that speed, and it finishes when its audio is over.
    @Test(.enabled(if: isEnabled, "set HEREBOOK_AUDIO_HARDWARE_TESTS=1 on a machine with an audio output"), arguments: [0.5, 2.0])
    func aSeekAtSpeedStartsAtOnceMovesAtThatSpeedAndFinishesOnTime(rate: Double) async throws {
        let (renderer, events, consumer) = await Self.rig(rate: rate)
        defer { consumer.cancel() }
        await renderer.enqueue(RenderItem(source: InMemoryPCMSource(PCMChunk(samples: Signal.sine(count: 12 * Self.sampleRate)))))
        try await renderer.play()
        try await Task.sleep(for: .milliseconds(2_500))

        await renderer.stop()
        // A second and a half of output, whatever the speed.
        let length = Int(1.5 * rate * Double(Self.sampleRate))
        let item = RenderItem(source: InMemoryPCMSource(PCMChunk(startSample: 50_000, samples: Signal.sine(count: length))))
        let enqueued = ContinuousClock.now
        await renderer.enqueue(item)
        #expect(await eventually { events.values.last == .started(item.id) })
        let startedAfter = Self.seconds(since: enqueued)
        #expect(startedAfter < 0.4, "started after \(startedAfter) s at \(rate)x")

        let first = try #require(await renderer.position())
        let firstAt = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(600))
        let second = try #require(await renderer.position())
        let between = Self.seconds(since: firstAt)
        let pace = Double(second.sample - first.sample) / (between * Double(Self.sampleRate))
        #expect(first.item == item.id && second.item == item.id)
        #expect(abs(pace - rate) <= 0.15 * rate, "the position moved at \(pace)x, playing at \(rate)x")
        #expect(abs(Double(second.sample - 50_000) / Double(Self.sampleRate) - Self.seconds(since: enqueued) * rate) <= 0.25 * rate)

        #expect(await eventually { events.values.last == .finished(item.id) })
        let finishedAfter = Self.seconds(since: enqueued)
        #expect(finishedAfter > 1.45 && finishedAfter < 2.2, "finished after \(finishedAfter) s at \(rate)x")
        await renderer.pause()
    }

    /// Pause and resume after seconds of playing at speed: play continues where it was,
    /// at once and at that speed.
    @Test(.enabled(if: isEnabled, "set HEREBOOK_AUDIO_HARDWARE_TESTS=1 on a machine with an audio output"), arguments: [0.5, 2.0])
    func pauseAndResumeAtSpeedContinueAtThatSpeed(rate: Double) async throws {
        let (renderer, events, consumer) = await Self.rig(rate: rate)
        defer { consumer.cancel() }
        let item = RenderItem(source: InMemoryPCMSource(PCMChunk(samples: Signal.sine(count: 15 * Self.sampleRate))))
        await renderer.enqueue(item)
        try await renderer.play()
        try await Task.sleep(for: .milliseconds(2_500))
        await renderer.pause()
        let paused = try #require(await renderer.position())
        #expect(abs(Double(paused.sample) / Double(Self.sampleRate) - 2.5 * rate) <= 0.3 * rate, "paused at \(paused.sample)")

        try await renderer.play()
        let resumed = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(700))
        let later = try #require(await renderer.position())
        let moved = Double(later.sample - paused.sample) / Double(Self.sampleRate)
        let expected = Self.seconds(since: resumed) * rate
        // The restart costs up to 45 ms of silence; then the same pace as before.
        #expect(abs(moved - expected) <= 0.2 * rate, "moved \(moved) s of the item in \(expected / rate) s at \(rate)x")
        #expect(events.values == [.started(item.id)])
        await renderer.pause()
    }

    @Test(.enabled(if: isEnabled, "set HEREBOOK_AUDIO_HARDWARE_TESTS=1 on a machine with an audio output"))
    func theDevicePathPlaysPausesAndFinishesByItself() async throws {
        let renderer = EngineAudioRenderer()
        let events = Collected<RendererEvent>()
        let stream = await renderer.events()
        let consumer = Task {
            for await event in stream { events.append(event) }
        }
        defer { consumer.cancel() }

        await renderer.setOutputGain(0, rampSeconds: 0)
        try await renderer.prepare()
        #expect(await !renderer.isEngineRunning)
        let item = RenderItem(source: InMemoryPCMSource(PCMChunk(samples: Signal.sine(count: 14_400))))
        await renderer.enqueue(item)
        try await renderer.play()
        #expect(await renderer.isEngineRunning)
        #expect(await eventually { events.values == [.started(item.id)] })

        // Pause keeps the graph and stops the engine; the position stays where it is.
        await renderer.pause()
        #expect(await !renderer.isEngineRunning)
        let paused = try #require(await renderer.position())
        try await Task.sleep(for: .milliseconds(100))
        #expect(await renderer.position() == paused)
        #expect(paused.item == item.id && paused.sample < 14_400)

        // Play continues and the item ends by itself: nobody renders by hand here.
        try await renderer.play()
        #expect(await eventually { events.values == [.started(item.id), .finished(item.id)] })
        #expect(await renderer.position() == nil)
        #expect(await renderer.isEngineRunning)
        await renderer.stop()
        await renderer.pause()
        #expect(await !renderer.isEngineRunning)
    }

    @Test(.enabled(if: isEnabled, "set HEREBOOK_AUDIO_HARDWARE_TESTS=1 on a machine with an audio output"))
    func anUnderrunIsReportedOnTheDeviceClock() async throws {
        let renderer = EngineAudioRenderer()
        let events = Collected<RendererEvent>()
        let stream = await renderer.events()
        let consumer = Task {
            for await event in stream { events.append(event) }
        }
        defer { consumer.cancel() }

        await renderer.setOutputGain(0, rampSeconds: 0)
        let source = GrowingSource()
        let item = RenderItem(source: source)
        await renderer.enqueue(item)
        try await renderer.play()
        // A quarter of a second of real silence, then the stall.
        #expect(await eventually { events.values == [.stalled(item.id)] })
        source.feed(Signal.sine(count: 4_800))
        source.finish()
        #expect(await eventually { events.values == [.stalled(item.id), .started(item.id), .finished(item.id)] })
        await renderer.pause()
    }
}
