import Foundation
import Synchronization

/// Canonical PCM (`CanonicalAudio`) of one item, pulled a chunk at a time. An item is a
/// stored piece or a sentence rendered by an on-device voice (decision 83: nothing of a
/// response still arriving plays).
///
/// Implemented by `AudioCodec` (a streaming MP3 decoder reading a `PieceByteSource`, already
/// positioned at the sample playback enters at) and by `InMemoryPCMSource`. Pulled by
/// `Playback`'s renderer, one consumer per source.
///
/// Invariants:
/// - `next` returns a chunk of 1...`maxSamples` samples that starts where the previous one
///   ended (`startSample` of the first chunk is where the source was positioned), or nil
///   when the item is over. After nil it keeps returning nil.
/// - When the audio is not there yet (a slow read or decode), `next` suspends until it is.
///   It does not return an empty chunk and it does not invent silence: the renderer is
///   what notices an underrun.
/// - It throws when the bytes cannot be read or decoded, and `CancellationError` when the
///   pulling task is canceled. A source that threw is finished.
/// - No more than about one chunk is decoded ahead of what was asked for: memory stays
///   bounded by the consumer's window, not by the length of the piece (PLAN 6.9).
public protocol PCMSource: Sendable {
    func next(maxSamples: Int) async throws -> PCMChunk?
}

/// A `PCMSource` over samples that are already in memory: an on-device voice's sentence,
/// or a scripted item in a test.
public final class InMemoryPCMSource: PCMSource {
    private let chunk: PCMChunk
    /// Index into `chunk.samples` of the next sample to hand out.
    private let cursor = Mutex(0)

    public init(_ chunk: PCMChunk) {
        self.chunk = chunk
    }

    public func next(maxSamples: Int) async throws -> PCMChunk? {
        try Task.checkCancellation()
        let samples = chunk.samples
        let range: Range<Int>? = cursor.withLock { next in
            guard next < samples.count else { return nil }
            let upper = min(samples.count, next + max(maxSamples, 1))
            defer { next = upper }
            return next..<upper
        }
        return range.map { PCMChunk(startSample: chunk.startSample + $0.lowerBound, samples: Array(samples[$0])) }
    }
}
