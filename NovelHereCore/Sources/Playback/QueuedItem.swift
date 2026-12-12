import Foundation
import ListeningContracts

/// One item of the renderer's queue: what was asked for, what its source has delivered,
/// how far that was handed to the player node, and which events it has had.
///
/// Used by `EngineAudioRenderer` only.
struct QueuedItem {
    /// Unique per `enqueue`, so a late answer of a removed item's pull task is recognized
    /// even when the caller enqueues the same `RenderItemID` again.
    let serial: UInt64
    let id: RenderItemID
    let gain: Float
    let fadeInSamples: Int
    var endSample: Int?

    let gate = PullGate()
    var pull: Task<Void, Never>?
    /// A permit was granted and its chunk has not come back yet.
    var hasPermit = false

    var audio = HeldAudio()
    /// The item sample the source was positioned at; nil until its first chunk.
    var firstSample: Int?
    /// The next item sample to hand to the player node.
    var cursor = 0
    /// Timeline sample (`RenderClock`) of the first sample handed to the player node; nil
    /// while nothing of the item is or was on it.
    var timelineStart: Int64?
    /// One past the timeline sample of the last sample handed to the player node. Kept
    /// when the timeline has forgotten the rendered segments: `finished` waits on it.
    var timelineEnd: Int64?
    /// Nothing more comes from the source: it ended, threw, or the item's end was reached.
    var sourceIsDone = false
    var hasFailed = false
    /// Samples accepted from the source so far.
    var deliveredSamples = 0

    var hasStarted = false
    var isStalled = false
    /// Timeline sample of the first audio scheduled after `stalled` was sent.
    var recoveryPoint: Int64?
    /// Rendered position when the item became the head of the queue.
    var turnStart: Int64?

    init(serial: UInt64, item: RenderItem) {
        self.serial = serial
        id = item.id
        gain = item.gain.isFinite ? item.gain : 1
        fadeInSamples = max(item.fadeInSamples, 0)
        endSample = item.endSample
    }

    /// Held samples not yet handed to the player node.
    var unscheduledSamples: Int {
        guard let end = audio.end else { return 0 }
        return max(end - cursor, 0)
    }

    /// Everything the item will ever play is on the player node (or it has nothing).
    var isExhausted: Bool { sourceIsDone && unscheduledSamples == 0 }

    /// Takes the next chunk of the source: clips it to the item's end, applies gain and
    /// fade-in, holds it. A chunk that breaks the `PCMSource` contract (empty, or not
    /// contiguous with the one before) fails the item.
    mutating func accept(_ chunk: PCMChunk) {
        guard !chunk.isEmpty, chunk.startSample == audio.end ?? chunk.startSample else {
            sourceIsDone = true
            hasFailed = true
            return
        }
        var playable = chunk
        if let endSample {
            sourceIsDone = chunk.endSample >= endSample
            guard let clipped = chunk.clipped(to: Int.min..<endSample) else { return }
            playable = clipped
        }
        let first = firstSample ?? playable.startSample
        if firstSample == nil {
            firstSample = first
            cursor = first
        }
        let fadeOffset = playable.startSample - first
        if gain != 1 || fadeOffset < fadeInSamples {
            for index in playable.samples.indices {
                let position = fadeOffset + index
                let fade = position < fadeInSamples ? Float(position) / Float(fadeInSamples) : 1
                playable.samples[index] *= gain * fade
            }
        }
        audio.append(playable)
        deliveredSamples += playable.samples.count
    }

    /// Stops the pull task; its source is not asked again.
    func endPull() {
        pull?.cancel()
        gate.end()
    }
}
