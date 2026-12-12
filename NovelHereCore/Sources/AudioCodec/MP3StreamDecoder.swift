import Foundation
import ListeningContracts

/// MP3 bytes in, canonical PCM (`CanonicalAudio`) out, while the bytes are still arriving.
///
/// The bytes may come in blocks of any size, down to one byte: the samples are the same,
/// and the same as a whole-file decode at the same indices (M0 spike h,
/// docs/spikes/streaming-decode.md). Memory is one block and a frame; nothing of the piece
/// is kept but the offsets of its frames.
///
/// Used by `MP3PCMSource` (playback) and `PieceAnalysis` (timing), one decoder per pass.
/// Not thread-safe: its owner is an actor.
public final class MP3StreamDecoder {
    /// Where every frame decoded so far ends in the stream. Complete only for a decoder
    /// that started at the first byte.
    public private(set) var frames = MP3FrameMap()

    /// Bytes fed that are not part of any frame (decision 81's format check): data before
    /// the first frame, data between frames (a tag there included), a frame behind a
    /// trailing tag, and, once `finish` has been called, a frame or a tag cut off at the
    /// end. The tags where encoders write them (`MP3Metadata`: an ID3v2 tag in front of the
    /// first audio frame, APE and ID3v1 tags behind the last) and an information frame
    /// (Xing, Info, VBRI) are part of the format and not counted.
    public var strayByteCount: Int {
        framer.skippedByteCount + (isFinished ? framer.heldByteCount : 0)
    }

    private var framer: MP3Framer
    private let firstDecodedFrame: Int
    /// The bytes fed are the stream from its first byte: bytes without a frame are then
    /// not an MP3 stream, instead of the end of one.
    private let startsAtFirstByte: Bool
    private var decoder: MP3FrameDecoder?
    private var resampler: CanonicalResampler?
    private var hasReceivedBytes = false
    private var isFinished = false

    /// A decoder for a stream from its first byte.
    public convenience init() {
        self.init(firstDecodedFrame: 0)
    }

    /// A decoder for bytes that start at `byteOffset` of the stream, where frame
    /// `frameIndex` begins; not at the first byte, it needs the stream's header. Frames
    /// before `firstDecodedFrame` are passed over: the first sample given out is the
    /// first sample of that frame.
    init(byteOffset: Int = 0, frameIndex: Int = 0, streamHeader: MP3FrameHeader? = nil, firstDecodedFrame: Int) {
        framer = MP3Framer(byteOffset: byteOffset, frameIndex: frameIndex, streamHeader: streamHeader)
        self.firstDecodedFrame = firstDecodedFrame
        startsAtFirstByte = byteOffset == 0
    }

    /// The samples that the bytes so far make ready, in order. The decoder keeps the last
    /// 22 ms back until more bytes or `finish`.
    public func decode(_ data: Data) throws(MP3DecodeError) -> [Float] {
        guard !isFinished, !data.isEmpty else { return [] }
        hasReceivedBytes = true
        framer.append(data)
        return try decodeFrames(atEnd: false)
    }

    /// No more bytes will come: the remaining samples. A frame that was cut off is dropped.
    /// Throws `notMP3` when there were bytes and no frame in them.
    public func finish() throws(MP3DecodeError) -> [Float] {
        guard !isFinished else { return [] }
        var samples = try decodeFrames(atEnd: true)
        isFinished = true
        guard let decoder else {
            if hasReceivedBytes, startsAtFirstByte, frames.frameCount == 0 { throw .notMP3 }
            return samples
        }
        let tail = try decoder.finish()
        if let resampler {
            samples.append(contentsOf: try resampler.convert(tail))
            samples.append(contentsOf: try resampler.finish())
        } else {
            samples.append(contentsOf: tail)
        }
        return samples
    }

    private func decodeFrames(atEnd: Bool) throws(MP3DecodeError) -> [Float] {
        var samples: [Float] = []
        while let frame = try framer.next(atEnd: atEnd) {
            frames.append(frame)
            guard frame.index >= firstDecodedFrame else { continue }
            let decoded = try frameDecoder(for: frame.header).decode(frame.bytes)
            if let resampler {
                samples.append(contentsOf: try resampler.convert(decoded))
            } else {
                samples.append(contentsOf: decoded)
            }
        }
        return samples
    }

    private func frameDecoder(for header: MP3FrameHeader) throws(MP3DecodeError) -> MP3FrameDecoder {
        if let decoder { return decoder }
        let created = try MP3FrameDecoder(header: header)
        if header.sampleRate != CanonicalAudio.sampleRate {
            resampler = try CanonicalResampler(sampleRate: header.sampleRate)
        }
        decoder = created
        return created
    }
}
