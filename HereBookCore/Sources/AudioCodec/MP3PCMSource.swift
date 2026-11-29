import Foundation
import ListeningContracts

/// The audio of one piece as canonical PCM, decoded from its MP3 bytes as they are asked
/// for, from `startSample` on. This is what `Listening` puts into a `RenderItem` for a
/// stored piece and for a response that is still arriving (PLAN 6.7 rule 5, 6.9).
///
/// It reads a few thousand bytes, decodes them, and reads again only when those samples
/// have been handed out, so it holds well under a second of audio whatever the piece's
/// length. While the response has not delivered the next bytes, `next` is suspended in the
/// byte source's `read`; cancelling the pulling task ends that wait.
///
/// A start in the middle is exact: decoding begins some frames early (`MP3SeekPlan`). For
/// the constant-frame streams Azure sends the bytes before that point are not read at all.
public actor MP3PCMSource: PCMSource {
    /// Bytes asked of the byte source at a time: 30 frames, 0.72 s, of Azure's default format.
    static let readLength = 4_320

    private let bytes: any PieceByteSource
    private let startSample: Int
    private var decoder: MP3StreamDecoder?
    private var readOffset = 0
    /// Decoded samples not yet handed out.
    private var pending: [Float] = []
    private var pendingStart = 0
    /// Index on the piece's timeline of `pending[pendingStart]`.
    private var nextSample: Int
    /// Samples still to throw away before `startSample` is reached.
    private var samplesToDiscard = 0
    private var isOver = false

    /// `startSample` is on the piece's timeline at the canonical rate; the first chunk
    /// starts there. Past the end of the audio the source is over at once.
    public init(bytes: any PieceByteSource, startSample: Int = 0) {
        self.bytes = bytes
        self.startSample = max(startSample, 0)
        nextSample = max(startSample, 0)
    }

    public func next(maxSamples: Int) async throws -> PCMChunk? {
        do {
            return try await nextChunk(maxSamples: max(maxSamples, 1))
        } catch {
            // A source that threw is finished.
            isOver = true
            pending = []
            pendingStart = 0
            throw error
        }
    }

    private func nextChunk(maxSamples: Int) async throws -> PCMChunk? {
        while true {
            try Task.checkCancellation()
            if pendingStart < pending.count {
                let end = min(pending.count, pendingStart + maxSamples)
                let chunk = PCMChunk(startSample: nextSample, samples: Array(pending[pendingStart..<end]))
                nextSample += chunk.samples.count
                pendingStart = end
                return chunk
            }
            guard !isOver else { return nil }
            let decoder = try await openedDecoder()
            let data = try await bytes.read(at: readOffset, maxLength: Self.readLength)
            readOffset += data.count
            if data.isEmpty {
                isOver = true
                keep(try decoder.finish())
            } else {
                keep(try decoder.decode(data))
            }
        }
    }

    /// Replaces the samples that were handed out with new ones, less those in front of the
    /// start.
    private func keep(_ samples: [Float]) {
        let discarded = min(samplesToDiscard, samples.count)
        samplesToDiscard -= discarded
        pending = Array(samples.dropFirst(discarded))
        pendingStart = 0
    }

    // MARK: - Positioning

    private func openedDecoder() async throws -> MP3StreamDecoder {
        if let decoder { return decoder }
        let opened = startSample == 0 ? MP3StreamDecoder() : try await decoderAtStart()
        decoder = opened
        return opened
    }

    /// A decoder positioned for `startSample`: at the frame it must begin with when that
    /// frame's place in the bytes is certain, otherwise at the first byte, passing over
    /// the frames in between.
    private func decoderAtStart() async throws -> MP3StreamDecoder {
        var probe = MP3Framer()
        var first: MP3Framer.Frame?
        var probed = 0
        while first == nil {
            let data = try await bytes.read(at: probed, maxLength: Self.readLength)
            probed += data.count
            probe.append(data)
            first = try probe.next(atEnd: data.isEmpty)
            // No frame in all the bytes: the decoder from the start reports it.
            if data.isEmpty { break }
        }
        guard let first else { return MP3StreamDecoder() }

        let plan = MP3SeekPlan(startSample: startSample, header: first.header)
        samplesToDiscard = startSample - plan.firstDecodedSample
        if plan.firstDecodedFrame > 0, first.header.hasConstantFrameLength, !probe.hasVariableBitRateTag {
            let frameLength = first.header.frameByteCount
            let offset = first.byteOffset + plan.firstDecodedFrame * frameLength
            if try await framesStart(at: offset, like: first.header) {
                readOffset = offset
                return MP3StreamDecoder(
                    byteOffset: offset, frameIndex: plan.firstDecodedFrame, streamHeader: first.header,
                    firstDecodedFrame: plan.firstDecodedFrame)
            }
        }
        return MP3StreamDecoder(firstDecodedFrame: plan.firstDecodedFrame)
    }

    /// Whether three frames with exactly this header follow each other from `offset`: the
    /// check that the arithmetic found a frame boundary of this stream.
    private func framesStart(at offset: Int, like header: MP3FrameHeader) async throws -> Bool {
        let frameLength = header.frameByteCount
        let needed = 2 * frameLength + MP3FrameHeader.byteCount
        var found: [UInt8] = []
        while found.count < needed {
            let data = try await bytes.read(at: offset + found.count, maxLength: needed - found.count)
            if data.isEmpty { return false }
            found.append(contentsOf: data)
        }
        return (0..<3).allSatisfy { MP3FrameHeader(found, at: $0 * frameLength) == header }
    }
}
