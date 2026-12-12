import Foundation
import ListeningContracts
import Playback
import Synchronization

/// Polls `condition` until it holds, for at most about two seconds. For the places where a
/// test must wait for another task (a source's pull task, an event consumer).
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// Values collected from another task, in order.
final class Collected<Element: Sendable>: Sendable {
    private let items = Mutex<[Element]>([])

    var values: [Element] { items.withLock { $0 } }

    func append(_ element: Element) {
        items.withLock { $0.append(element) }
    }
}

/// Test signals. No audio of any book: everything is generated.
enum Signal {
    /// A ramp in which sample `index` has the value (index + 1) / 2^17: every value is
    /// exact in a Float and names its own index, so a rendered sample can be traced back
    /// to the source sample it came from.
    static func ramp(_ range: Range<Int>) -> [Float] {
        range.map { Float($0 + 1) / 131_072 }
    }

    /// The index of a ramp sample; nil for a value that is not an exact ramp value.
    static func rampIndex(_ value: Float) -> Int? {
        let scaled = value * 131_072
        guard scaled >= 1, scaled == scaled.rounded() else { return nil }
        return Int(scaled) - 1
    }

    static func sine(frequency: Double = 440, amplitude: Float = 0.5, count: Int, phaseSample: Int = 0) -> [Float] {
        (0..<count).map {
            amplitude * Float(sin(2 * Double.pi * frequency * Double($0 + phaseSample) / Double(CanonicalAudio.sampleRate)))
        }
    }

    static func constant(_ value: Float, count: Int) -> [Float] {
        [Float](repeating: value, count: count)
    }

    /// The longest run of frames in `output` that are all below `level`.
    static func longestSilence(in output: ArraySlice<Float>, below level: Float = 0.001) -> Int {
        var longest = 0
        var run = 0
        for sample in output {
            run = abs(sample) < level ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }
}

/// Runs of rendered output: silence, exact ramp samples in order, or anything else.
enum Run: Equatable, CustomStringConvertible {
    case silence(Int)
    /// `count` frames holding ramp indices from `first` on, one after the other.
    case ramp(first: Int, count: Int)
    case other(Int)

    var description: String {
        switch self {
        case .silence(let count): "silence(\(count))"
        case .ramp(let first, let count): "ramp(\(first)..<\(first + count))"
        case .other(let count): "other(\(count))"
        }
    }

    static func runs(in output: [Float]) -> [Run] {
        var runs: [Run] = []
        var index = 0
        while index < output.count {
            var end = index + 1
            if output[index] == 0 {
                while end < output.count, output[end] == 0 { end += 1 }
                runs.append(.silence(end - index))
            } else if let first = Signal.rampIndex(output[index]) {
                while end < output.count, Signal.rampIndex(output[end]) == first + end - index { end += 1 }
                runs.append(.ramp(first: first, count: end - index))
            } else {
                while end < output.count, output[end] != 0, Signal.rampIndex(output[end]) == nil { end += 1 }
                runs.append(.other(end - index))
            }
            index = end
        }
        return runs
    }
}

/// A `PCMSource` the test feeds while it is being played: a response that is still
/// arriving. `next` suspends while nothing is there, as the contract demands.
final class GrowingSource: PCMSource {
    struct ReadFailure: Error {}

    private struct State {
        var pending: [Float] = []
        var nextSample: Int
        var hasEnded = false
        var hasFailed = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state: Mutex<State>

    init(startSample: Int = 0) {
        state = Mutex(State(nextSample: startSample))
    }

    func feed(_ samples: [Float]) {
        change { $0.pending += samples }
    }

    /// No more audio: `next` returns nil once what was fed is handed out.
    func finish() {
        change { $0.hasEnded = true }
    }

    /// `next` throws once what was fed is handed out.
    func fail() {
        change { $0.hasFailed = true }
    }

    private func change(_ body: (inout State) -> Void) {
        let waiter = state.withLock { state in
            body(&state)
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }

    func next(maxSamples: Int) async throws -> PCMChunk? {
        while true {
            try Task.checkCancellation()
            enum Step { case chunk(PCMChunk), end, failure, wait }
            let step: Step = state.withLock { state in
                if !state.pending.isEmpty {
                    let count = min(max(maxSamples, 1), state.pending.count)
                    let chunk = PCMChunk(startSample: state.nextSample, samples: Array(state.pending.prefix(count)))
                    state.pending.removeFirst(count)
                    state.nextSample += count
                    return .chunk(chunk)
                }
                if state.hasFailed { return .failure }
                return state.hasEnded ? .end : .wait
            }
            switch step {
            case .chunk(let chunk): return chunk
            case .end: return nil
            case .failure: throw ReadFailure()
            case .wait:
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        let resumeNow = state.withLock { state in
                            if !state.pending.isEmpty || state.hasEnded || state.hasFailed { return true }
                            state.waiter = continuation
                            return false
                        }
                        if resumeNow { continuation.resume() }
                    }
                } onCancel: {
                    change { _ in }
                }
            }
        }
    }
}

/// The time the renderer's output watch reads (`ProcessInfo.systemUptime` on a device),
/// moved by the test.
final class ManualUptime: Sendable {
    private let seconds = Mutex<TimeInterval>(1_000)

    var now: TimeInterval { seconds.withLock { $0 } }

    func advance(by interval: TimeInterval) {
        seconds.withLock { $0 += interval }
    }
}

/// An offline renderer with the events it has sent, and the waiting a test needs between
/// "the source has audio" and "the renderer holds it".
final class OfflineRig: Sendable {
    static let quantum = 512

    let renderer: EngineAudioRenderer
    let events = Collected<RendererEvent>()
    private let consumer: Task<Void, Never>

    /// With `uptime`, the renderer's output is watched on the passes `runTimedPass` runs.
    init(uptime: ManualUptime? = nil) async {
        var now: (@Sendable () -> TimeInterval)?
        if let uptime { now = { uptime.now } }
        renderer = EngineAudioRenderer(offlineMaximumFrameCount: Self.quantum, uptime: now)
        let stream = await renderer.events()
        let events = events
        consumer = Task {
            for await event in stream { events.append(event) }
        }
    }

    deinit {
        consumer.cancel()
    }

    /// Enqueues samples that are all there already, as one item.
    @discardableResult
    func enqueue(
        _ samples: [Float], startSample: Int = 0, endSample: Int? = nil, fadeInSamples: Int = 0, gain: Float = 1
    ) async -> RenderItemID {
        let item = RenderItem(
            source: InMemoryPCMSource(PCMChunk(startSample: startSample, samples: samples)),
            endSample: endSample, fadeInSamples: fadeInSamples, gain: gain)
        await renderer.enqueue(item)
        return item.id
    }

    @discardableResult
    func enqueue(_ source: any PCMSource, endSample: Int? = nil) async -> RenderItemID {
        let item = RenderItem(source: source, endSample: endSample)
        await renderer.enqueue(item)
        return item.id
    }

    /// Waits until every pull task has delivered what it can: its source is done, or it
    /// waits for room in the decode window.
    func settle() async {
        _ = await eventually { [renderer] in
            await renderer.snapshot().items.allSatisfy { $0.sourceIsDone || $0.isWaitingForRoom }
        }
    }

    /// Waits until the renderer has taken `samples` samples from the source of `item`.
    func waitForDelivery(of item: RenderItemID, samples: Int) async -> Bool {
        await eventually { [renderer] in
            await renderer.snapshot().items.first { $0.id == item }?.deliveredSamples == samples
        }
    }

    /// Renders `frames` frames, letting the pull tasks catch up every quarter second.
    func render(_ frames: Int, settling: Bool = true) async -> [Float] {
        var output: [Float] = []
        while output.count < frames {
            if settling { await settle() }
            let step = await renderer.renderOffline(frameCount: min(frames - output.count, 6_000))
            if step.isEmpty { break }
            output += step
        }
        return output
    }

    /// Waits for the event consumer to have seen exactly `expected`.
    func sawEvents(_ expected: [RendererEvent]) async -> Bool {
        await eventually { [events] in events.values == expected }
    }
}
