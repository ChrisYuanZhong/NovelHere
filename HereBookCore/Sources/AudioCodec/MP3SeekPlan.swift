import Foundation
import ListeningContracts

/// Where decoding starts so that the audio from a given sample on is exact.
///
/// A Layer III frame borrows bits from the frames before it and overlaps the samples of
/// the one before, so a decoder that starts in the middle is wrong for its first frames
/// (measured: at most 3 at 144 bytes per frame). `MP3PCMSource` starts this many frames
/// early and throws their samples away.
struct MP3SeekPlan: Equatable {
    /// The first frame handed to the decoder.
    let firstDecodedFrame: Int
    /// The canonical sample that frame starts at.
    let firstDecodedSample: Int

    /// Bytes of earlier frames a frame can borrow from, with room to spare (the format
    /// allows 511).
    private static let preRollBytes = 1_024

    init(startSample: Int, header: MP3FrameHeader) {
        let nativeSample = max(startSample, 0) * header.sampleRate / CanonicalAudio.sampleRate
        let preRollFrames = max(4, (Self.preRollBytes + header.frameByteCount - 1) / header.frameByteCount + 2)
        let earliest = max(0, nativeSample / header.samplesPerFrame - preRollFrames)
        // Only frames that start on a whole canonical sample: the resampler's output then
        // falls on the same samples as in a decode from the start.
        let scaled = header.samplesPerFrame * CanonicalAudio.sampleRate
        let step = header.sampleRate / Self.greatestCommonDivisor(scaled, header.sampleRate)
        firstDecodedFrame = earliest - earliest % step
        firstDecodedSample = firstDecodedFrame * scaled / header.sampleRate
    }

    private static func greatestCommonDivisor(_ a: Int, _ b: Int) -> Int {
        b == 0 ? a : greatestCommonDivisor(b, a % b)
    }
}
