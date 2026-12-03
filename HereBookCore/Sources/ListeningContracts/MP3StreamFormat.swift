import Foundation

/// The arithmetic of a constant-bit-rate MPEG Layer III stream without padding, which is
/// what Azure sends (measured, docs/spikes/azure-measurements.md: exactly 6,000 bytes per
/// second in 144-byte frames of 24 ms at the default format).
///
/// Who uses it: `Listening`, to turn the bytes of a response that is still arriving into
/// seconds of audio (buffer level, "delivered faster than playback"); `AudioCodec`, as the
/// expectation it checks real frame headers against. It is an estimate until a decoder has
/// seen the headers: where a count must be frame-accurate, `AudioCodec` reads the frames
/// in the bytes themselves (`MP3FrameMap`).
///
/// Invariant: every frame has the same whole number of bytes (the initializers refuse
/// combinations that would need padding frames), and the stream starts with a frame at
/// byte 0.
public struct MP3StreamFormat: Sendable, Hashable {
    /// Samples per second of the encoded audio.
    public let sampleRate: Int
    /// Bits per second.
    public let bitRate: Int

    /// Azure's default, `audio-24khz-48kbitrate-mono-mp3`.
    public static let azureDefault = MP3StreamFormat(validSampleRate: 24_000, bitRate: 48_000)

    /// Sample rates Layer III can carry (MPEG-1, MPEG-2 and MPEG-2.5).
    static let layer3SampleRates: Set<Int> = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000]

    /// Nil unless the rate is a Layer III rate and frames come out as a whole number of
    /// bytes (44.1 kHz streams, which alternate frame sizes, are refused).
    public init?(sampleRate: Int, bitRate: Int) {
        guard Self.layer3SampleRates.contains(sampleRate), bitRate > 0, bitRate % 8 == 0 else { return nil }
        let candidate = MP3StreamFormat(validSampleRate: sampleRate, bitRate: bitRate)
        guard (candidate.samplesPerFrame / 8 * bitRate) % sampleRate == 0 else { return nil }
        self = candidate
    }

    /// From an Azure output format name such as `audio-24khz-48kbitrate-mono-mp3`. Nil for
    /// every name that is not a mono MP3 format: those cannot be played while they arrive
    /// (PLAN 5.3: "Streaming playback supports MP3 output formats only in v1").
    public init?(azureOutputFormat name: String) {
        let parts = name.lowercased().split(separator: "-")
        guard parts.count == 5, parts[0] == "audio", parts[3] == "mono", parts[4] == "mp3",
              let kilohertz = Self.number(parts[1], suffix: "khz"),
              let kilobits = Self.number(parts[2], suffix: "kbitrate") else { return nil }
        self.init(sampleRate: kilohertz * 1_000, bitRate: kilobits * 1_000)
    }

    private init(validSampleRate: Int, bitRate: Int) {
        sampleRate = validSampleRate
        self.bitRate = bitRate
    }

    private static func number(_ part: Substring, suffix: String) -> Int? {
        guard part.hasSuffix(suffix) else { return nil }
        let digits = part.dropLast(suffix.count)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return Int(digits)
    }

    /// 1,152 for MPEG-1 rates (32 kHz and above), 576 for the lower ones.
    public var samplesPerFrame: Int { sampleRate >= 32_000 ? 1_152 : 576 }

    public var bytesPerFrame: Int { samplesPerFrame / 8 * bitRate / sampleRate }

    public var bytesPerSecond: Int { bitRate / 8 }

    public var frameDuration: TimeInterval { Double(samplesPerFrame) / Double(sampleRate) }

    /// Whole frames in the first `byteCount` bytes of a stream.
    public func frameCount(inBytes byteCount: Int) -> Int {
        max(byteCount, 0) / bytesPerFrame
    }

    /// Seconds of audio (1x) in the whole frames of the first `byteCount` bytes. A frame
    /// that has not arrived completely does not count.
    public func duration(ofBytes byteCount: Int) -> TimeInterval {
        Double(frameCount(inBytes: byteCount)) * frameDuration
    }

    /// Canonical samples (`CanonicalAudio`) the whole frames of `byteCount` bytes decode
    /// to, leaving the decoder's constant start-up offset aside.
    public func canonicalSampleCount(inBytes byteCount: Int) -> Int {
        frameCount(inBytes: byteCount) * samplesPerFrame * CanonicalAudio.sampleRate / sampleRate
    }

    /// The length in bytes of the longest run of whole frames that ends at or before
    /// `seconds`: where a stream is cut to keep the audio up to that time.
    public func byteCount(keepingSeconds seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        // In samples, so that a time that is exactly a frame boundary keeps that frame.
        let samples = Int((seconds * Double(sampleRate)).rounded())
        return samples / samplesPerFrame * bytesPerFrame
    }
}
