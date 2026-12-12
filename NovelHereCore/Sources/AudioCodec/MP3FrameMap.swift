import Foundation
import ListeningContracts

/// How many frames one MP3 stream holds and where the last one ends, as read from their
/// headers while decoding.
///
/// Built by `MP3StreamDecoder`; `PieceAnalysis` hands it on in `AnalyzedAudio`, where it
/// counts the frames of the format check and the length of the audio. `MP3StreamFormat`
/// gives the same figures by arithmetic for the streams Azure sends; this is what is
/// really in the bytes, tag and stray bytes included.
public struct MP3FrameMap: Sendable, Equatable {
    /// Samples per second of the encoded audio; 0 until the first frame was seen.
    public private(set) var sampleRate = 0
    /// 1,152 or 576; 0 until the first frame was seen.
    public private(set) var samplesPerFrame = 0
    /// Whole frames seen.
    public private(set) var frameCount = 0
    /// Length of the stream up to the end of its last whole frame.
    public private(set) var byteCount = 0

    public init() {}

    mutating func append(_ frame: MP3Framer.Frame) {
        if frameCount == 0 {
            sampleRate = frame.header.sampleRate
            samplesPerFrame = frame.header.samplesPerFrame
        }
        frameCount += 1
        byteCount = frame.endOffset
    }

    /// Seconds of audio (1x) in the whole frames.
    public var duration: TimeInterval {
        sampleRate > 0 ? Double(frameCount * samplesPerFrame) / Double(sampleRate) : 0
    }
}
