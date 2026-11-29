import Foundation
import ListeningContracts

/// Where the frames of one MP3 stream end, as read from their headers while decoding.
///
/// Built by `MP3StreamDecoder`; `PieceAnalysis` hands it on in `AnalyzedAudio`, where it
/// turns the time a cut response is kept up to into the byte count the file is cut to
/// (PLAN 6.7 rule 5). `MP3StreamFormat` gives the same figures by arithmetic for the
/// streams Azure sends; this is what is really in the bytes, tag and stray bytes included.
public struct MP3FrameMap: Sendable, Equatable {
    /// Samples per second of the encoded audio; 0 until the first frame was seen.
    public private(set) var sampleRate = 0
    /// 1,152 or 576; 0 until the first frame was seen.
    public private(set) var samplesPerFrame = 0
    /// Stream offset just past each frame, in order.
    private var frameEnds: [Int] = []

    public init() {}

    mutating func append(_ frame: MP3Framer.Frame) {
        if frameEnds.isEmpty {
            sampleRate = frame.header.sampleRate
            samplesPerFrame = frame.header.samplesPerFrame
        }
        frameEnds.append(frame.endOffset)
    }

    public var frameCount: Int { frameEnds.count }

    /// Length of the stream up to the end of its last whole frame.
    public var byteCount: Int { frameEnds.last ?? 0 }

    /// Seconds of audio (1x) in the whole frames.
    public var duration: TimeInterval { seconds(ofFrames: frameCount) }

    /// Seconds of audio in the first `frames` frames.
    public func seconds(ofFrames frames: Int) -> TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(min(max(frames, 0), frameCount) * samplesPerFrame) / Double(sampleRate)
    }

    /// Whole frames that end at or before `seconds`.
    public func frameCount(keepingSeconds seconds: TimeInterval) -> Int {
        guard let samples = sampleIndex(seconds) else { return 0 }
        return min(samples / samplesPerFrame, frameCount)
    }

    /// The fewest whole frames that reach `seconds`; every frame when the stream is shorter.
    public func frameCount(coveringSeconds seconds: TimeInterval) -> Int {
        guard let samples = sampleIndex(seconds) else { return 0 }
        return min((samples + samplesPerFrame - 1) / samplesPerFrame, frameCount)
    }

    /// Length of the stream up to the end of its first `frames` frames: where the file is
    /// cut to keep exactly those.
    public func byteCount(ofFrames frames: Int) -> Int {
        let count = min(frames, frameCount)
        return count > 0 ? frameEnds[count - 1] : 0
    }

    /// The length the file is cut to so that it ends on the last frame boundary at or
    /// before `seconds`.
    public func byteCount(keepingSeconds seconds: TimeInterval) -> Int {
        byteCount(ofFrames: frameCount(keepingSeconds: seconds))
    }

    /// The length the file is cut to so that it ends on the first frame boundary at or
    /// after `seconds`.
    public func byteCount(coveringSeconds seconds: TimeInterval) -> Int {
        byteCount(ofFrames: frameCount(coveringSeconds: seconds))
    }

    /// In samples, so that a time that is exactly a frame boundary lands on it.
    private func sampleIndex(_ seconds: TimeInterval) -> Int? {
        guard sampleRate > 0, seconds.isFinite, seconds > 0 else { return nil }
        return Int((seconds * Double(sampleRate)).rounded())
    }
}
