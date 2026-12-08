import AudioToolbox
import Foundation
import ListeningContracts

/// The `AudioRenderer` of PLAN 6.9 on one long-lived `AVAudioEngine`: player node -> main
/// mixer, in the canonical format, at 1x (the speed is a synthesis setting).
///
/// Created once by the app and called by `Listening`'s `PlaybackCoordinator`. The audio
/// session, Now Playing and remote commands are not its business; what it offers the code
/// that owns them is `rebuild()` (media-services reset), `pause()` (keeps the engine) and
/// `isEngineRunning` (all three in the contract).
///
/// How it works:
/// - Each item's source is pulled by a task of its own into PCM the renderer holds, in
///   queue order, up to `RendererLimits.decodeWindowSeconds` (see `grantPulls`). Only
///   `RendererLimits.scheduledHorizonSeconds` of it is on the player node, as buffers
///   scheduled back to back; the rest can still be truncated or dropped.
/// - `RenderClock` turns the player node's sample time into the sample being rendered,
///   and `RenderTimeline` turns that into an item and a sample. Every event and
///   `position()` is derived from those two in `service()`; no completion handler is used,
///   so nothing stale can arrive after `stop()`, `truncate` or `rebuild()`.
/// - `service()` runs after every change (a chunk arrived, a command) and, while playing,
///   from a timer: when the clock makes the next event due, at least every `tickInterval`,
///   and every `rampTickInterval` while the output level moves (`nextTickDelay`). With the
///   offline output there is no timer: the test's `renderOffline` runs it after every
///   rendered quantum instead.
/// - The device path and the tested one differ in one place, outside this type's logic:
///   who calls `service()`.
/// - The player node runs whenever the renderer is playing, also with nothing to play, so
///   that the clock measures an underrun; it is stopped and restarted (never paused) to
///   begin audio after a gap, to take scheduled audio back, and around a pause.
///
/// Where this reads the contract in its own way: events are sent by the `service()` that
/// first sees their sample rendered, so they come up to one render quantum late offline,
/// and about `dueSlack` late on a device (see `RendererEvent`).
///
/// On audio hardware every restart of the player node (resume, a truncation inside the
/// horizon, audio after an underrun) puts 30 to 45 ms of silence before the audio that
/// follows; offline there is none. Measured on a Mac: docs/spikes/playback-engine.md.
public actor EngineAudioRenderer: AudioRenderer {
    /// Samples asked of a source per call: half a second.
    static let pullSamples = CanonicalAudio.sampleRate / 2
    /// The longest wait between two timed passes while playing on a device: the player node
    /// holds `RendererLimits.scheduledHorizonSeconds`, so a top-up every tenth of a second
    /// leaves it far from running dry. What the clock makes due sooner wakes the timer
    /// sooner (`nextTickDelay`); otherwise the actor wakes ten times a second, through hours
    /// of listening in the background.
    package static let tickInterval = Duration.milliseconds(100)
    /// The wait while the output level moves: every pass steps the level, and the mixer
    /// smooths a step over one render quantum only, so the steps stay small.
    package static let rampTickInterval = Duration.milliseconds(20)
    /// How long after an event's sample is due the timer looks: the player's clock moves
    /// once per hardware render cycle (about 10 ms), so the pass then sees the sample
    /// rendered.
    package static let dueSlack = Duration.milliseconds(10)
    /// The engine started and the player did not.
    private static let playerStartFailedCode = Int(kAudioUnitErr_CannotDoInCurrentContext)

    private let output: GraphOutput
    private var graph: AudioGraph?
    /// Counts graphs, so a configuration change of a discarded engine is ignored.
    private var graphSerial: UInt64 = 0
    private var ticker: Task<Void, Never>?

    /// The mode: playing or paused, whatever is queued.
    private var isPlaying = false
    private var gain = OutputGainRamp()

    private var queue: [QueuedItem] = []
    private var nextSerial: UInt64 = 0
    private var timeline = RenderTimeline()
    private var clock = RenderClock()
    /// The player node is running and has not yet delivered everything scheduled on it:
    /// the next buffer joins without a gap.
    private var playerHasAudio = false
    private var subscribers = EventBroadcaster()

    /// A renderer that plays through the audio hardware.
    public init() {
        output = .device
    }

    /// A renderer whose output is pulled with `renderOffline` instead of being played: the
    /// same graph in the engine's manual rendering mode, for tests without audio hardware.
    package init(offlineMaximumFrameCount: Int) {
        output = .offline(maximumFrameCount: offlineMaximumFrameCount)
    }

    isolated deinit {
        ticker?.cancel()
        for item in queue { item.endPull() }
        graph?.shutDown()
    }

    // MARK: AudioRenderer

    public func events() -> AsyncStream<RendererEvent> {
        subscribers.subscribe { [weak self] id in
            Task { await self?.removeSubscriber(id) }
        }
    }

    public func prepare() throws(RendererError) {
        _ = try preparedGraph()
    }

    public func rebuild() {
        let lastPosition = position()
        discardQueue()
        ticker?.cancel()
        ticker = nil
        graph?.shutDown()
        graph = nil
        isPlaying = false
        playerHasAudio = false
        timeline = RenderTimeline()
        clock = RenderClock()
        gain.finish()
        _ = try? preparedGraph()
        subscribers.send(.engineReset(lastPosition: lastPosition))
    }

    public func enqueue(_ item: RenderItem) {
        _ = try? preparedGraph()
        service()
        nextSerial += 1
        var queued = QueuedItem(serial: nextSerial, item: item)
        if queue.isEmpty { queued.turnStart = clock.rendered }
        let gate = queued.gate
        let source = item.source
        let serial = queued.serial
        queued.pull = Task { [weak self] in
            while await gate.wait() {
                let pulled: Pulled
                do {
                    pulled = try await source.next(maxSamples: Self.pullSamples).map(Pulled.chunk) ?? .end
                } catch {
                    pulled = .failure
                }
                guard let self, await self.receive(pulled, from: serial) else { return }
            }
        }
        queue.append(queued)
        grantPulls()
    }

    public func truncate(_ item: RenderItemID, atSample sample: Int) {
        service()
        guard let index = queue.firstIndex(where: { $0.id == item }) else { return }
        if let end = queue[index].endSample, end <= sample { return }
        queue[index].endSample = sample
        // Nothing delivered yet: the chunks are clipped as they arrive.
        guard let deliveredEnd = queue[index].audio.end else { return }
        // On the player node past the point: take back what it has not delivered. Only
        // then, because that restarts the player node under whatever is playing.
        if timeline.holds(item: queue[index].serial, fromItemSample: sample, after: clock.rendered) { unschedule() }
        // What it has delivered cannot be taken back: the item then ends there, now.
        queue[index].audio.truncate(at: max(sample, queue[index].cursor))
        if deliveredEnd >= sample {
            queue[index].sourceIsDone = true
            queue[index].endPull()
        }
        service()
    }

    public func play() throws(RendererError) {
        let graph = try preparedGraph()
        do throws(RendererError) {
            if !graph.isEngineRunning {
                // Playing with a stopped engine: the system stopped it. Whatever the
                // player node still holds is scheduled again from where it had got to.
                if isPlaying { unschedule() }
                try graph.startEngine()
            }
            isPlaying = true
            service()
            // A `play` that returns means the engine is rendering and the player node runs:
            // what a caller that only has the `AudioRenderer` protocol can rely on (PLAN 7).
            guard graph.isEngineRunning, graph.isPlayerRunning else {
                throw .engineStartFailed(code: Self.playerStartFailedCode)
            }
        } catch {
            // Paused holds nothing on the player node, as `pause` leaves it: what was just
            // scheduled goes back to the queue (`service` has read the clock), so the next
            // `play` restarts the player from the same sample.
            if playerHasAudio { unschedule() }
            graph.pauseEngine()
            becomePaused()
            throw error
        }
        startTicker()
    }

    public func pause() {
        guard isPlaying else { return }
        service()
        // The player node is stopped, not paused (see `AudioGraph`): what it had not
        // delivered goes back to the queue and is scheduled again by `play`.
        unschedule()
        graph?.pauseEngine()
        becomePaused()
    }

    public func stop() {
        service()
        discardQueue()
        timeline = RenderTimeline()
        graph?.stopPlayer()
        playerHasAudio = false
        service()
    }

    public func setOutputGain(_ gain: Float, rampSeconds: TimeInterval) {
        service()
        // Paused, nothing is audible: there is no step to avoid and no output to ramp over.
        self.gain.set(gain, over: isPlaying ? rampSeconds : 0)
        graph?.outputVolume = self.gain.current
    }

    public func position() -> RenderPosition? {
        service()
        guard let head = queue.first, head.firstSample != nil else { return nil }
        // At a join this is the next item while the head still waits for its `finished`.
        if let entry = timeline.entry(at: clock.rendered), let item = queue.first(where: { $0.serial == entry.item }) {
            return RenderPosition(item: item.id, sample: entry.sample)
        }
        return RenderPosition(item: head.id, sample: head.cursor)
    }

    /// `AudioRenderer.isEngineRunning`: the engine of the current graph renders. False
    /// without a graph.
    public var isEngineRunning: Bool { graph?.isEngineRunning ?? false }

    // MARK: Offline output and inspection (tests)

    /// Renders `frameCount` frames of the offline output, a quantum at a time, servicing
    /// the queue after each quantum as the timer does on a device. Returns fewer frames
    /// (none while paused) when the engine is not rendering.
    package func renderOffline(frameCount: Int) -> [Float] {
        guard case .offline(let quantum) = output else { return [] }
        var rendered: [Float] = []
        rendered.reserveCapacity(frameCount)
        service()
        while rendered.count < frameCount, isPlaying, let graph {
            let frames = graph.renderOffline(frameCount: min(frameCount - rendered.count, quantum))
            guard !frames.isEmpty else { break }
            rendered += frames
            service()
        }
        return rendered
    }

    /// What the queue holds, for tests that must wait for the pull tasks before rendering.
    package func snapshot() -> RendererSnapshot {
        RendererSnapshot(
            isPlaying: isPlaying, outputGain: gain.current,
            subscriberCount: subscribers.subscriberCount,
            scheduledSamples: Int(max(timeline.scheduledEnd - clock.rendered, 0)),
            playerStartCount: graph?.playerStartCount ?? 0,
            buffersAtLastStart: graph?.buffersAtLastStart ?? 0,
            items: queue.map {
                .init(id: $0.id, deliveredSamples: $0.deliveredSamples, heldSamples: $0.audio.sampleCount,
                      sourceIsDone: $0.sourceIsDone, hasStarted: $0.hasStarted,
                      isWaitingForRoom: !$0.sourceIsDone && !$0.hasPermit)
            })
    }

    /// Posts the engine's configuration-change notification for the current graph.
    package func postConfigurationChange() {
        graph?.postConfigurationChange()
    }

    // MARK: Graph

    private func preparedGraph() throws(RendererError) -> AudioGraph {
        if let graph { return graph }
        graphSerial += 1
        let serial = graphSerial
        let graph = try AudioGraph(output: output) { [weak self] in
            Task { await self?.configurationChanged(ofGraph: serial) }
        }
        graph.outputVolume = gain.current
        self.graph = graph
        return graph
    }

    /// The engine stopped itself because the hardware format changed (PLAN 7).
    private func configurationChanged(ofGraph serial: UInt64) {
        guard serial == graphSerial, graph != nil else { return }
        rebuild()
    }

    private func startTicker() {
        guard output == .device, ticker == nil else { return }
        let first = nextTickDelay()
        ticker = Task { [weak self] in
            var delay = first
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard let self else { return }
                delay = await self.tick()
            }
        }
    }

    /// The mode becomes paused: no timer, and a level ramp ends at its target (nothing is
    /// audible, so there is no step to avoid).
    private func becomePaused() {
        isPlaying = false
        ticker?.cancel()
        ticker = nil
        gain.finish()
        graph?.outputVolume = gain.current
    }

    /// One timed pass; returns the wait before the next one.
    private func tick() -> Duration {
        guard isPlaying else { return Self.tickInterval }
        service()
        return nextTickDelay()
    }

    /// The wait before the next timed pass: until the clock makes the head's next event due
    /// (and `dueSlack`), at most `tickInterval`; `rampTickInterval` while the output level
    /// moves. Commands and arriving chunks run their own pass.
    package func nextTickDelay() -> Duration {
        if gain.isMoving { return Self.rampTickInterval }
        guard let due = nextDueSample() else { return Self.tickInterval }
        let seconds = Double(max(due - clock.rendered, 0)) / Self.samplesPerSecond
        return min(.seconds(seconds) + Self.dueSlack, Self.tickInterval)
    }

    /// The timeline sample from which the clock alone makes the head's next event due (see
    /// `sendEvents`); nil when only a chunk or a command can.
    private func nextDueSample() -> Int64? {
        guard isPlaying, let head = queue.first else { return nil }
        if !head.hasStarted, let start = head.timelineStart { return start + 1 }
        if head.isStalled, let point = head.recoveryPoint { return point + 1 }
        if head.isExhausted, let end = head.timelineEnd { return end }
        guard !head.isStalled, !head.sourceIsDone, head.unscheduledSamples == 0 else { return nil }
        // The end of the grace before `stalled`.
        let grace = Int64(RendererLimits.stallGraceSeconds * Self.samplesPerSecond)
        return max(timeline.scheduledEnd, head.turnStart ?? clock.rendered) + grace
    }

    private func removeSubscriber(_ id: UInt64) {
        subscribers.remove(id)
    }

    // MARK: Pulling

    private enum Pulled: Sendable {
        case chunk(PCMChunk)
        case end
        case failure
    }

    /// The answer of an item's pull task. False when the task has nothing more to do.
    private func receive(_ pulled: Pulled, from serial: UInt64) -> Bool {
        guard let index = queue.firstIndex(where: { $0.serial == serial }), !queue[index].sourceIsDone else {
            return false
        }
        queue[index].hasPermit = false
        switch pulled {
        case .chunk(let chunk):
            queue[index].accept(chunk)
        case .end:
            queue[index].sourceIsDone = true
        case .failure:
            queue[index].sourceIsDone = true
            queue[index].hasFailed = true
        }
        let isDone = queue[index].sourceIsDone
        if isDone { queue[index].endPull() }
        service()
        return !isDone
    }

    /// Lets the pull tasks go on that have room. Sources are filled in queue order: the
    /// first item whose source is not done pulls while it and the items before it (all
    /// done) hold less than the decode window, and the one item behind it gets its first
    /// chunk, so that it can follow without a gap when the source before it turns out to
    /// have ended. Items further back wait: nothing of theirs is needed before the ones in
    /// front have played, and their chunks would use up the window of a long queue.
    /// What is held is at most the window and two chunks, however many items are queued.
    private func grantPulls() {
        let window = CanonicalAudio.sampleCount(forSeconds: RendererLimits.decodeWindowSeconds)
        var held = 0
        var openSources = 0
        for index in queue.indices where openSources < 2 {
            held += queue[index].audio.sampleCount
            guard !queue[index].sourceIsDone else { continue }
            openSources += 1
            let hasRoom = openSources == 1 ? held < window : queue[index].deliveredSamples == 0
            guard hasRoom, !queue[index].hasPermit else { continue }
            queue[index].hasPermit = true
            queue[index].gate.grant()
        }
    }

    private func discardQueue() {
        for item in queue { item.endPull() }
        queue = []
    }

    // MARK: Service

    /// One pass over the queue: read the clock, send what the render position implies,
    /// let go of played audio, top the player node up, let the pull tasks continue.
    private func service() {
        let renderedBefore = clock.rendered
        clock.read(playerSampleTime: graph?.playerSampleTime)
        if playerHasAudio, clock.rendered >= timeline.scheduledEnd { playerHasAudio = false }

        gain.advance(by: Double(clock.rendered - renderedBefore) / Self.samplesPerSecond)
        if let graph, graph.outputVolume != gain.current { graph.outputVolume = gain.current }

        sendEvents()
        for index in queue.indices {
            guard let sample = timeline.itemSample(of: queue[index].serial, at: clock.rendered) else { continue }
            queue[index].audio.release(before: sample)
        }
        schedule()
        grantPulls()
    }

    /// Canonical samples the output consumes per second: it plays at 1x.
    private static let samplesPerSecond = Double(CanonicalAudio.sampleRate)

    private func sendEvents() {
        while let head = queue.first {
            if !head.hasStarted {
                if let start = head.timelineStart, clock.rendered > start {
                    queue[0].hasStarted = true
                    queue[0].isStalled = false
                    queue[0].recoveryPoint = nil
                    subscribers.send(.started(head.id))
                }
            } else if head.isStalled, let point = head.recoveryPoint, clock.rendered > point {
                queue[0].isStalled = false
                queue[0].recoveryPoint = nil
                subscribers.send(.recovered(head.id))
            }
            // Over when its last sample was rendered; at once when it played nothing.
            guard head.isExhausted, clock.rendered >= head.timelineEnd ?? .min else { break }
            subscribers.send(head.hasFailed ? .failed(head.id) : .finished(head.id))
            queue.removeFirst()
            // The next item's turn began where this one's audio ended, not at its event.
            if !queue.isEmpty { queue[0].turnStart = head.timelineEnd ?? head.turnStart ?? clock.rendered }
        }
        timeline.removeRendered(before: clock.rendered)

        // An underrun: the head's turn has come, everything scheduled was rendered, and
        // its source has nothing more yet.
        guard isPlaying, let head = queue.first, !head.isStalled, !head.sourceIsDone,
              head.unscheduledSamples == 0, clock.rendered >= timeline.scheduledEnd
        else { return }
        let silentSince = max(timeline.scheduledEnd, head.turnStart ?? clock.rendered)
        if Double(clock.rendered - silentSince) >= RendererLimits.stallGraceSeconds * Self.samplesPerSecond {
            queue[0].isStalled = true
            queue[0].recoveryPoint = nil
            subscribers.send(.stalled(head.id))
        }
    }

    /// Hands held audio to the player node until it has `scheduledHorizonSeconds` of audio
    /// beyond the render position, in queue order. Buffers under a tenth of the horizon
    /// are only scheduled when they are all an item has.
    private func schedule() {
        guard isPlaying, let graph, graph.isEngineRunning else { return }
        let horizon = Int64(RendererLimits.scheduledHorizonSeconds * Self.samplesPerSecond)
        let start = playerHasAudio ? timeline.scheduledEnd : max(timeline.scheduledEnd, clock.rendered)

        var planned: [(index: Int, itemStart: Int, count: Int)] = []
        var end = start
        for index in queue.indices {
            let available = Int64(queue[index].unscheduledSamples)
            let count = min(available, horizon - (end - clock.rendered))
            if count > 0, count == available || count >= horizon / 10 {
                planned.append((index, queue[index].cursor, Int(count)))
                end += count
            }
            // The next item follows only when this one is on the player node to its end.
            guard queue[index].sourceIsDone, count == available else { break }
        }
        guard !planned.isEmpty || !graph.isPlayerRunning else { return }

        // After a gap the player node is restarted, so the audio begins exactly where its
        // output had got to (`clock.rendered`); otherwise the buffers join what it holds.
        let isRestart = !playerHasAudio
        if isRestart { graph.stopPlayer() }
        var position = start
        for plan in planned {
            let audio = queue[plan.index].audio
            graph.schedule(count: plan.count) { audio.copy(from: plan.itemStart, count: plan.count, to: $0) }
            timeline.append(item: queue[plan.index].serial, itemStart: plan.itemStart, count: plan.count, at: position)
            if queue[plan.index].timelineStart == nil { queue[plan.index].timelineStart = position }
            queue[plan.index].timelineEnd = position + Int64(plan.count)
            if queue[plan.index].isStalled, queue[plan.index].recoveryPoint == nil {
                queue[plan.index].recoveryPoint = position
            }
            queue[plan.index].cursor += plan.count
            position += Int64(plan.count)
        }
        guard isRestart else { return }
        do {
            try graph.startPlayer()
        } catch {
            unschedule()
            return
        }
        clock.playerRestarted()
        playerHasAudio = !planned.isEmpty
    }

    /// Stops the player node and gives the queue back what it had not delivered. The clock
    /// must have been read just before.
    private func unschedule() {
        graph?.stopPlayer()
        playerHasAudio = false
        for (serial, sample) in timeline.cut(at: clock.rendered) {
            guard let index = queue.firstIndex(where: { $0.serial == serial }) else { continue }
            queue[index].cursor = sample
            if let start = queue[index].timelineStart, start < clock.rendered {
                queue[index].timelineEnd = clock.rendered
            } else {
                // Nothing of it had left the player node.
                queue[index].timelineStart = nil
                queue[index].timelineEnd = nil
            }
        }
    }
}
