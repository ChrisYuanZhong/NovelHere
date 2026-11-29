import Foundation
import ListeningContracts

/// The decoded samples of one queued item that the renderer still holds: everything the
/// player node has not delivered yet. Contiguous, in item samples.
///
/// Used by `EngineAudioRenderer` only. Samples are stored as they will be played (the
/// item's gain and fade-in already applied).
struct HeldAudio {
    private var chunks: [PCMChunk] = []

    /// Samples held, including a first chunk that is partly behind the player already.
    private(set) var sampleCount = 0

    /// One past the last held sample; nil while nothing was ever appended.
    private(set) var end: Int?

    mutating func append(_ chunk: PCMChunk) {
        chunks.append(chunk)
        sampleCount += chunk.samples.count
        end = chunk.endSample
    }

    /// Lets go of the chunks that lie wholly before `sample`.
    mutating func release(before sample: Int) {
        let released = chunks.prefix { $0.endSample <= sample }
        guard !released.isEmpty else { return }
        sampleCount -= released.reduce(0) { $0 + $1.samples.count }
        chunks.removeFirst(released.count)
    }

    /// Drops the samples at and after `sample`.
    mutating func truncate(at sample: Int) {
        guard let end, sample < end else { return }
        chunks = chunks.compactMap { $0.clipped(to: Int.min..<sample) }
        sampleCount = chunks.reduce(0) { $0 + $1.samples.count }
        self.end = sample
    }

    /// Copies `count` samples starting at item sample `start`, all of which are held.
    func copy(from start: Int, count: Int, to destination: UnsafeMutablePointer<Float>) {
        var written = 0
        for chunk in chunks where chunk.endSample > start && written < count {
            let offset = max(start + written - chunk.startSample, 0)
            let length = min(chunk.samples.count - offset, count - written)
            guard length > 0 else { continue }
            chunk.samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                (destination + written).update(from: base + offset, count: length)
            }
            written += length
        }
    }
}
